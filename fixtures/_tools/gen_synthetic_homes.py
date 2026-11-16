"""Generates fixtures/synthetic-homes/{family-house,power-user-house}.json. Expected values are hand-computed from ROLES §6."""
import json, sys, os

OUT = sys.argv[1]
SPK = 1 + 4 + 8 + 512 + 16384 + 131072 + 262144   # speaker: pause, volume_set, mute, play_media, play, browse, repeat
TVF = 1 + 4 + 8 + 128 + 256 + 512 + 16384        # tv / streamer
GRP = 1 + 4 + 8 + 512 + 16384

MODULES = lambda cams, vac, rooms=True: {"launch_alarm": True, "goodnight": True, "comfort_schedule": False, "smart_comfort": False,
                             "space": True, "cameras": cams, "vacuum": vac, "countdowns": True, "builder_desk": False,
                             "ai_brief": False, "flight_plan": False, "weather": True, "room_sensors": rooms,
                             "house_check": False, "morrowdock": False}

class Home:
    def __init__(s):
        s.areas, s.devices, s.entities, s.states = [], [], [], []
    def area(s, aid, name):
        s.areas.append({"area_id": aid, "name": name, "floor_id": None, "aliases": [], "icon": None})
    def dev(s, did, name, man, model, area):
        s.devices.append({"id": did, "name": name, "name_by_user": None, "manufacturer": man, "model": model, "area_id": area})
    def ent(s, eid, platform, device, friendly, state="unknown", area=None, original_name=None, category=None,
            disabled=None, hidden=None, registry=True, **attrs):
        if registry:
            s.entities.append({"entity_id": eid, "platform": platform, "device_id": device, "area_id": area, "name": None,
                               "original_name": original_name, "entity_category": category, "disabled_by": disabled, "hidden_by": hidden})
        if disabled is None:
            a = {"friendly_name": friendly}; a.update(attrs)
            s.states.append({"entity_id": eid, "state": state, "attributes": a})

def light(h, eid, platform, dev, name, kmin=2200):
    h.ent(eid, platform, dev, name, "off", supported_color_modes=["color_temp"], min_color_temp_kelvin=kmin, max_color_temp_kelvin=6500)

def person(eid, pid, wakes, notify):
    return {"id": pid, "person": eid, "notify": notify, "wakes": wakes, "legacy_key": None, "private_sources": [], "builder_desk": False}

def write(fid, desc, h, config, services, expected, accepted):
    doc = {"fixture": "synthetic-home", "id": fid, "version": 1, "description": desc,
           "ha": {"config": config, "areas": h.areas, "devices": h.devices, "entities": h.entities, "states": h.states, "services": services},
           "expected": expected, "accepted_config": accepted}
    with open(os.path.join(OUT, fid + ".json"), "w") as f:
        json.dump(doc, f, indent=1, ensure_ascii=False); f.write("\n")

def roles_from(expected):
    return {k: v["pick"] for k, v in expected["roles"].items()}

def P(pick, conf, ask=False):
    return {"pick": pick, "confidence": conf, "ask": ask}

# ---------------------------------------------------------------- family house (GB, metric, 24h)
h = Home()
for aid, name in [("primary_bedroom", "Primary bedroom"), ("kids_room", "Kids room"), ("guest_room", "Guest room"),
                  ("living_room", "Living room"), ("kitchen", "Kitchen"), ("upstairs_landing", "Upstairs landing"),
                  ("hallway", "Hallway"), ("garden", "Garden"), ("family_bathroom", "Family bathroom")]:
    h.area(aid, name)
D = h.dev
D("dev_bedroom_nest", "Bedroom Nest", "Google", "Nest Audio", "primary_bedroom")
D("dev_kitchen_nest", "Kitchen Nest", "Google", "Nest Mini", "kitchen")
D("dev_home_group", "Home group", "Google", "Google Cast Group", None)
D("dev_lg_tv", "Living room TV", "LG", "OLED55C3", "living_room")
D("dev_gtv", "Living room Google TV", "Google", "Chromecast with Google TV", "living_room")
D("dev_pb_ceiling", "Primary bedroom ceiling", "Signify", "Hue White Ambiance", "primary_bedroom")
D("dev_pb_bedside", "Primary bedroom bedside", "Signify", "Hue Go", "primary_bedroom")
D("dev_kids_night", "Kids nightlight", "IKEA", "TRADFRI bulb E14 WS", "kids_room")
D("dev_living_light", "Living room", "Signify", "Hue White Ambiance", "living_room")
D("dev_kitchen_light", "Kitchen", "Signify", "Hue White Ambiance", "kitchen")
D("dev_garden_lights", "Garden string lights", "Meross", "MSS110", "garden")
D("dev_fridge_plug", "Fridge plug", "TP-Link", "Kasa KP115", "kitchen")
D("dev_ecobee_up", "Upstairs", "ecobee", "SmartThermostat Premium", "upstairs_landing")
D("dev_ecobee_down", "Downstairs", "ecobee", "SmartThermostat Premium", "hallway")
D("dev_rs_pb", "Primary bedroom sensor", "ecobee", "SmartSensor", "primary_bedroom")
D("dev_rs_kids", "Kids room sensor", "ecobee", "SmartSensor", "kids_room")
D("dev_met", "Forecast", "Met.no", "Forecast", None)
D("dev_netatmo_out", "Garden module", "Netatmo", "Outdoor Module", "garden")
D("dev_nas", "NAS", "Synology", "DS920+", None)
D("dev_doorbell", "Front doorbell", "Ring", "Video Doorbell Pro 2", "hallway")
D("dev_garden_cam", "Garden camera", "Ring", "Stick Up Cam Battery", "garden")
D("dev_ring_alarm", "Ring Alarm", "Ring", "Alarm Base Station", "hallway")
D("dev_roomba_down", "Downstairs Roomba", "iRobot", "Roomba j7", "living_room")
D("dev_roomba_up", "Upstairs Roomba", "iRobot", "Roomba i3", "upstairs_landing")
D("dev_pixel", "Jordan's Pixel", "Google", "Pixel 9", None)
D("dev_gemini", "Google AI", "Google", "Gemini", None)
E = h.ent
E("media_player.bedroom_nest", "cast", "dev_bedroom_nest", "Bedroom Nest", "idle", supported_features=SPK, volume_level=0.25)
E("media_player.kitchen_nest", "cast", "dev_kitchen_nest", "Kitchen Nest", "idle", supported_features=SPK, volume_level=0.3)
E("media_player.home_group", "cast", "dev_home_group", "Home group", "off", supported_features=GRP)
E("media_player.living_room_tv", "webostv", "dev_lg_tv", "Living room TV", "off", device_class="tv", supported_features=TVF)
E("media_player.living_room_google_tv", "cast", "dev_gtv", "Living room Google TV", "off", supported_features=TVF)
light(h, "light.primary_bedroom_ceiling", "hue", "dev_pb_ceiling", "Primary bedroom ceiling")
light(h, "light.primary_bedroom_bedside", "hue", "dev_pb_bedside", "Primary bedroom bedside")
light(h, "light.kids_nightlight", "tradfri", "dev_kids_night", "Kids nightlight")
light(h, "light.living_room", "hue", "dev_living_light", "Living room")
light(h, "light.kitchen", "hue", "dev_kitchen_light", "Kitchen")
E("switch.garden_string_lights", "meross_lan", "dev_garden_lights", "Garden string lights", "off")
E("switch.fridge_plug", "tplink", "dev_fridge_plug", "Fridge plug", "on")
for side, dev in [("upstairs", "dev_ecobee_up"), ("downstairs", "dev_ecobee_down")]:
    E(f"climate.{side}", "ecobee", dev, side.capitalize(), "heat", hvac_modes=["off", "heat", "cool", "heat_cool"],
      supported_features=387, current_temperature=20.5, temperature=21)
    E(f"sensor.{side}_current_temperature", "ecobee", dev, f"{side.capitalize()} Current temperature", "20.5",
      original_name="Current temperature", device_class="temperature", unit_of_measurement="°C")
E("sensor.primary_bedroom_temperature", "ecobee", "dev_rs_pb", "Primary bedroom sensor Temperature", "19.5",
  original_name="Temperature", device_class="temperature", unit_of_measurement="°C")
E("sensor.kids_room_temperature", "ecobee", "dev_rs_kids", "Kids room sensor Temperature", "20.0",
  original_name="Temperature", device_class="temperature", unit_of_measurement="°C")
E("weather.forecast_home", "met", "dev_met", "Forecast Home", "rainy", supported_features=3, temperature=9, temperature_unit="°C")
E("sensor.garden_module_temperature", "netatmo", "dev_netatmo_out", "Garden module Temperature", "8.4",
  original_name="Temperature", device_class="temperature", unit_of_measurement="°C")
E("sensor.nas_cpu_temperature", "synology_dsm", "dev_nas", "NAS CPU temperature", "41",
  original_name="CPU temperature", device_class="temperature", unit_of_measurement="°C")
for eid, name in [("calendar.family_shared", "Family"), ("calendar.jordan", "Jordan"), ("calendar.taylor", "Taylor"),
                  ("calendar.school_term_dates", "School term dates")]:
    E(eid, "google", None, name, "off")
E("calendar.holidays_in_united_kingdom", "holiday", None, "Holidays in United Kingdom", "off")
E("todo.homework", "google_tasks", None, "Homework", "3", supported_features=95)
E("todo.shopping_list", "shopping_list", None, "Shopping list", "5", supported_features=15)
E("person.jordan", "person", None, "Jordan", "home", user_id="user_jordan", device_trackers=["device_tracker.jordans_pixel"])
E("person.taylor", "person", None, "Taylor", "home", user_id="user_taylor", device_trackers=[])
E("person.sam", "person", None, "Sam", "home", device_trackers=[])
E("device_tracker.jordans_pixel", "mobile_app", "dev_pixel", "Jordan's Pixel", "home", source_type="gps")
E("camera.front_doorbell", "ring", "dev_doorbell", "Front doorbell", "idle", supported_features=2)
E("sensor.front_doorbell_battery", "ring", "dev_doorbell", "Front doorbell Battery", "87", original_name="Battery",
  category="diagnostic", device_class="battery", unit_of_measurement="%")
E("event.front_doorbell_ding", "ring", "dev_doorbell", "Front doorbell Ding", "unknown", original_name="Ding",
  device_class="doorbell", event_types=["ding"])
E("camera.garden", "ring", "dev_garden_cam", "Garden camera", "idle", supported_features=2)
E("alarm_control_panel.home_alarm", "ring", "dev_ring_alarm", "Home alarm", "disarmed", supported_features=3)
E("vacuum.downstairs_roomba", "roomba", "dev_roomba_down", "Downstairs Roomba", "docked", supported_features=14204)
E("vacuum.upstairs_roomba", "roomba", "dev_roomba_up", "Upstairs Roomba", "docked", supported_features=14204)
E("ai_task.google_ai_task", "google_generative_ai_conversation", "dev_gemini", "Google AI Task", "unknown", supported_features=1)

fam_exp = {
    "home": {"name": "Home", "zone": "zone.home"},
    "rooms": sorted([{"area": "primary_bedroom", "kind": "bedroom"}, {"area": "kids_room", "kind": "kids"},
                     {"area": "guest_room", "kind": "guest"}, {"area": "living_room", "kind": "living"},
                     {"area": "kitchen", "kind": "kitchen"}, {"area": "upstairs_landing", "kind": "hallway"},
                     {"area": "hallway", "kind": "hallway"}, {"area": "garden", "kind": "outdoor"},
                     {"area": "family_bathroom", "kind": "bathroom"}], key=lambda r: r["area"]),
    "people": {"ask": True, "list": [
        {"id": "jordan", "person": "person.jordan", "wakes": True, "notify": "notify.mobile_app_jordans_pixel"},
        {"id": "sam", "person": "person.sam", "wakes": False, "notify": None},
        {"id": "taylor", "person": "person.taylor", "wakes": True, "notify": None}]},
    "roles": {
        "bedroom": P("primary_bedroom", "high"),
        "sleep_speaker": P("media_player.bedroom_nest", "high"),
        "alarm_speaker": P(None, "high"),
        "sleep_sound_on": P("speaker", "high"),
        "wake_lights": P(["light.primary_bedroom_bedside", "light.primary_bedroom_ceiling"], "high"),
        "ring_lights": P([], "high"),
        "goodnight_off": P({"lights": "all", "switches": ["switch.garden_string_lights"], "media": "all", "except": []}, "high"),
        "thermostat": P("climate.downstairs", "low", True),
        "thermostat_sensor": P("sensor.downstairs_current_temperature", "high"),
        "indoor_temperature": P([{"temperature": "sensor.kids_room_temperature", "humidity": None, "area": "kids_room", "weight": 1},
                                 {"temperature": "sensor.primary_bedroom_temperature", "humidity": None, "area": "primary_bedroom", "weight": 1}], "low", True),
        "weather": P(["weather.forecast_home", "open_meteo"], "high"),
        "weather_feels_like": P(None, "none"),
        "agenda_calendars": P(["calendar.family_shared", "calendar.jordan", "calendar.school_term_dates", "calendar.taylor"], "high"),
        "wake_rule_calendars": P(["calendar.family_shared", "calendar.jordan", "calendar.taylor"], "high"),
        "wake_rule_due": P(False, "high"),
        "due": P(["todo.homework"], "low", True),
        "vacuum": P("vacuum.downstairs_roomba", "low", True),
        "vacuum_map": P(None, "none"),
        "cameras": P([{"entity": "camera.front_doorbell", "slot": "front", "last_event": None, "battery": True},
                      {"entity": "camera.garden", "slot": "yard", "last_event": None, "battery": True}], "low", True),
        "doorbell": P("event.front_doorbell_ding", "high"),
        "security": P("alarm_control_panel.home_alarm", "high"),
        "tvs": P([{"media_player": "media_player.living_room_tv", "remote": None, "streamer": "media_player.living_room_google_tv",
                   "area": "living_room", "extras": []}], "high"),
        "ai": P(None, "low", True),
        "hidden": P([], "high"),
    },
    "modules": MODULES(True, True),
    "defaults": {"time_format": "24h", "units": "metric"},
}
fam_acc = {"version": 1, "home": fam_exp["home"],
           "people": [person("person.jordan", "jordan", True, "notify.mobile_app_jordans_pixel"),
                      person("person.sam", "sam", False, None), person("person.taylor", "taylor", True, None)],
           "rooms": fam_exp["rooms"], "roles": roles_from(fam_exp), "screens": [], "modules": fam_exp["modules"], "countdowns": []}
write("family-house",
      "Three people (one without an HA user), nine areas, GB, metric, 24h. Tests: bedroom chosen among kids and guest rooms; a Cast group and a Google TV not taken for the sleep speaker; two equal thermostats (ask); sensors on either thermostat kept out of room readings; outdoor and CPU temperatures excluded; a holiday calendar excluded and a school term calendar kept as agenda (not due); a todo list with due dates as the only due source (so no wake rule); two equal vacuums (ask); Ring doorbell event over the camera; an AI Task that is offered but never pre-selected; a person with a phone notify target.",
      h, {"location_name": "Home", "latitude": 51.75, "longitude": -1.26, "elevation": 70, "unit_system": "metric",
          "time_zone": "Europe/London", "country": "GB", "language": "en", "version": "2026.11.1"},
      {"notify": ["mobile_app_jordans_pixel"]}, fam_exp, fam_acc)

# ---------------------------------------------------------------- power-user house (US, imperial, 12h)
h = Home()
for aid, name in [("bedroom", "Bedroom"), ("living_room", "Living Room"), ("kitchen", "Kitchen"), ("office", "Office"),
                  ("bathroom", "Bathroom"), ("patio", "Patio")]:
    h.area(aid, name)
D, E = h.dev, h.ent
D("dev_sonos", "Bedroom Sonos", "Sonos", "Beam", "bedroom")
D("dev_bed_tv", "Bedroom TV", "Sony", "KD-55X85K", "bedroom")
D("dev_liv_tv", "Living Room TV", "Sony", "KD-65X85K", "living_room")
D("dev_bed_atvr", "Bedroom TV remote", "Google", "Android TV Remote", "bedroom")
D("dev_liv_atvr", "Living Room TV remote", "Google", "Android TV Remote", "living_room")
D("dev_bed_appletv", "Bedroom Apple TV", "Apple", "Apple TV 4K", "bedroom")
D("dev_liv_appletv", "Living Room Apple TV", "Apple", "Apple TV 4K", "living_room")
D("dev_kitchen_homepod", "Kitchen speaker", "Apple", "HomePod mini", "kitchen")
D("dev_office_homepod", "Office speaker", "Apple", "HomePod mini", "office")
D("dev_tstat", "Main thermostat", "Generic", "Smart thermostat", "living_room")
D("dev_roborock", "Roborock Qrevo", "Roborock", "Qrevo", "living_room")
D("dev_accu", "Home Town", "AccuWeather", "Forecast", None)
D("dev_weatherkit", "Apple Weather", "Apple", "WeatherKit", None)
for did, name in [("dev_island1", "Kitchen island 1"), ("dev_island2", "Kitchen island 2"), ("dev_table", "Kitchen table")]:
    D(did, name, "Govee", "H6008", "kitchen")
for did, name, area in [("dev_bed_lamp", "Bedroom lamp", "bedroom"), ("dev_liv_lamp", "Living Room lamp", "living_room"),
                        ("dev_office_lamp", "Office lamp", "office"), ("dev_patio_string", "Patio string lights", "patio"),
                        ("dev_spare_plug", "Spare smart plug", "office"), ("dev_rack", "Network rack", "office")]:
    D(did, name, "TP-Link", "HS103", area)
D("dev_front_cam", "Front door", "eufy", "Video Doorbell Dual", None)
D("dev_drive_cam", "Driveway", "eufy", "SoloCam S340", None)
D("dev_living_cam", "Living Room", "eufy", "Indoor Cam S350", "living_room")
D("dev_arlo_doorbell", "Arlo doorbell", "Arlo", "Essential Video Doorbell", None)
E("media_player.sonos_bedroom", "sonos", "dev_sonos", "Bedroom Sonos", "idle", supported_features=SPK, volume_level=0.22)
E("media_player.sony_bedroom", "braviatv", "dev_bed_tv", "Bedroom TV", "off", device_class="tv", supported_features=TVF)
E("media_player.sony_living_room", "braviatv", "dev_liv_tv", "Living Room TV", "off", device_class="tv", supported_features=TVF)
E("remote.bedroom_google_tv", "androidtv_remote", "dev_bed_atvr", "Bedroom TV", "off")
E("remote.living_room_google_tv", "androidtv_remote", "dev_liv_atvr", "Living Room TV", "off")
E("media_player.apple_tv_bedroom", "apple_tv", "dev_bed_appletv", "Bedroom Apple TV", "standby", supported_features=TVF)
E("media_player.apple_tv_living_room", "apple_tv", "dev_liv_appletv", "Living Room Apple TV", "standby", supported_features=TVF)
E("media_player.speaker_kitchen", "apple_tv", "dev_kitchen_homepod", "Kitchen speaker", "idle", supported_features=SPK)
E("media_player.speaker_office", "apple_tv", "dev_office_homepod", "Office speaker", "idle", supported_features=SPK)
for room, area in [("office", "office"), ("kitchen", "kitchen"), ("patio", "patio")]:
    E(f"sensor.{room}_air_temperature", "template", None, f"{room.capitalize()} air temperature", "73", area=area,
      device_class="temperature", unit_of_measurement="°F")
    E(f"sensor.{room}_air_humidity", "template", None, f"{room.capitalize()} air humidity", "55", area=area,
      device_class="humidity", unit_of_measurement="%")
E("climate.main_thermostat", "homekit_controller", "dev_tstat", "Thermostat", "off", hvac_modes=["off", "heat", "cool"],
  supported_features=385, current_temperature=74, temperature=None)
E("sensor.main_thermostat_current_temperature", "homekit_controller", "dev_tstat", "Thermostat Current temperature", "74",
  original_name="Current temperature", device_class="temperature", unit_of_measurement="°F")
E("vacuum.roborock_qrevo", "roborock", "dev_roborock", "Roborock Qrevo", "docked", supported_features=14204)
E("image.roborock_qrevo_map_0", "roborock", "dev_roborock", "Roborock Qrevo Map 0", "2026-11-14T08:00:00+00:00", original_name="Map 0")
E("select.roborock_qrevo_selected_map", "roborock", "dev_roborock", "Roborock Qrevo Selected map", "Map 0", original_name="Selected map", options=["Map 0"])
E("sensor.roborock_qrevo_battery", "roborock", "dev_roborock", "Roborock Qrevo Battery", "100", original_name="Battery",
  category="diagnostic", device_class="battery", unit_of_measurement="%")
E("weather.home_town", "accuweather", "dev_accu", "Home Town", "sunny", supported_features=3, temperature=78, temperature_unit="°F")
E("sensor.home_town_realfeel_temperature", "accuweather", "dev_accu", "Home Town RealFeel temperature", "80",
  original_name="RealFeel temperature", device_class="temperature", unit_of_measurement="°F")
E("weather.apple_weather_home", "weatherkit", "dev_weatherkit", "Apple Weather Home", "sunny", supported_features=3, temperature=78, temperature_unit="°F")
for eid, dev, name in [("light.island_pendant_1", "dev_island1", "Kitchen island 1"), ("light.island_pendant_2", "dev_island2", "Kitchen island 2"),
                       ("light.table_pendant", "dev_table", "Kitchen table")]:
    light(h, eid, "govee_light_local", dev, name, kmin=2700)
for eid, dev, name in [("switch.bedside_lamp", "dev_bed_lamp", "Bedroom lamp"), ("switch.sofa_lamp", "dev_liv_lamp", "Living Room lamp"),
                       ("switch.desk_lamp", "dev_office_lamp", "Office lamp"), ("switch.string_lights_patio", "dev_patio_string", "Patio string lights"),
                       ("switch.spare_smart_plug", "dev_spare_plug", "Spare smart plug")]:
    E(eid, "tplink", dev, name, "off")
E("switch.network_rack", "tplink", "dev_rack", "Network rack", "on", hidden="user")
E("light.old_porch", "hue", None, "Old porch", disabled="user")
for cam, dev, name in [("front_door", "dev_front_cam", "Front door"), ("driveway", "dev_drive_cam", "Driveway"),
                       ("living_room", "dev_living_cam", "Living Room")]:
    E(f"camera.{cam}", "eufy_security", dev, name, "idle", supported_features=2)
    E(f"image.{cam}_event_image", "eufy_security", dev, f"{name} Event image", "2026-11-14T07:10:00+00:00", original_name="Event image")
E("camera.arlo_doorbell", "aarlo", "dev_arlo_doorbell", "Arlo doorbell", "idle", supported_features=2)
E("binary_sensor.arlo_doorbell_ding", "aarlo", "dev_arlo_doorbell", "Arlo doorbell ding", "off", original_name="Ding")
E("calendar.avery", "google", None, "Avery", "off")
E("calendar.household", "google", None, "Household", "off")
E("calendar.coursework", "remote_calendar", None, "Coursework", "off")
D("dev_flightday", "Flight Day", "Flight Day", "Flight Day", None)
D("dev_fd_screen", "Flight Day · Bedroom TV", "Flight Day", "Screen", "bedroom")
E("switch.flightday_alarm_enabled", "flightday", "dev_flightday", "Flight Day Alarm enabled", "on", original_name="Alarm enabled")
E("switch.flightday_screen_scr_tvbed_alarm", "flightday", "dev_fd_screen", "Flight Day Bedroom TV alarm", "on", original_name="Alarm")
E("sensor.flightday_launch_state", "flightday", "dev_flightday", "Flight Day Launch state", "idle", original_name="Launch state", device_class="enum")
E("person.avery", "person", None, "Avery", "home", user_id="user_avery", device_trackers=[])
E("person.jamie", "person", None, "Jamie", "home", user_id="user_jamie", device_trackers=[])

pu_exp = {
    "home": {"name": "Home", "zone": "zone.home"},
    "rooms": sorted([{"area": "bedroom", "kind": "bedroom"}, {"area": "living_room", "kind": "living"},
                     {"area": "kitchen", "kind": "kitchen"}, {"area": "office", "kind": "office"},
                     {"area": "bathroom", "kind": "bathroom"}, {"area": "patio", "kind": "outdoor"}], key=lambda r: r["area"]),
    "people": {"ask": True, "list": [
        {"id": "avery", "person": "person.avery", "wakes": True, "notify": None},
        {"id": "jamie", "person": "person.jamie", "wakes": True, "notify": None}]},
    "roles": {
        "bedroom": P("bedroom", "high"),
        "sleep_speaker": P("media_player.sonos_bedroom", "high"),
        "alarm_speaker": P(None, "high"),
        "sleep_sound_on": P("speaker", "high"),
        "wake_lights": P(["switch.bedside_lamp"], "high"),
        "ring_lights": P([], "high"),
        "goodnight_off": P({"lights": "all", "switches": ["switch.bedside_lamp", "switch.desk_lamp", "switch.sofa_lamp",
                                                         "switch.string_lights_patio"], "media": "all", "except": []}, "high"),
        "thermostat": P("climate.main_thermostat", "high"),
        "thermostat_sensor": P("sensor.main_thermostat_current_temperature", "high"),
        "indoor_temperature": P([{"temperature": "sensor.kitchen_air_temperature", "humidity": "sensor.kitchen_air_humidity", "area": "kitchen", "weight": 1},
                                 {"temperature": "sensor.office_air_temperature", "humidity": "sensor.office_air_humidity", "area": "office", "weight": 1}], "low", True),
        "weather": P(["weather.apple_weather_home", "weather.home_town", "open_meteo"], "high"),
        "weather_feels_like": P("sensor.home_town_realfeel_temperature", "high"),
        "agenda_calendars": P(["calendar.avery", "calendar.household"], "high"),
        "wake_rule_calendars": P(["calendar.avery", "calendar.household"], "high"),
        "wake_rule_due": P(True, "high"),
        "due": P(["calendar.coursework"], "low", True),
        "vacuum": P("vacuum.roborock_qrevo", "high"),
        "vacuum_map": P("image.roborock_qrevo_map_0", "high"),
        "cameras": P([{"entity": "camera.arlo_doorbell", "slot": "front", "last_event": None, "battery": True},
                      {"entity": "camera.driveway", "slot": "drive", "last_event": "image.driveway_event_image", "battery": True},
                      {"entity": "camera.front_door", "slot": "front", "last_event": "image.front_door_event_image", "battery": True},
                      {"entity": "camera.living_room", "slot": "indoor", "last_event": "image.living_room_event_image", "battery": True}], "low", True),
        "doorbell": P("binary_sensor.arlo_doorbell_ding", "low", True),
        "security": P(None, "none"),
        "tvs": P([{"media_player": "media_player.sony_bedroom", "remote": "remote.bedroom_google_tv", "streamer": "media_player.apple_tv_bedroom",
                   "area": "bedroom", "extras": ["bravia_picture_off", "bring_to_front"]},
                  {"media_player": "media_player.sony_living_room", "remote": "remote.living_room_google_tv", "streamer": "media_player.apple_tv_living_room",
                   "area": "living_room", "extras": ["bravia_picture_off", "bring_to_front"]}], "high"),
        "ai": P(None, "none"),
        "hidden": P([], "high"),
    },
    "modules": MODULES(True, True),
    "defaults": {"time_format": "12h", "units": "imperial"},
}
pu_acc = {"version": 1, "home": pu_exp["home"],
          "people": [person("person.avery", "avery", True, None), person("person.jamie", "jamie", True, None)],
          "rooms": pu_exp["rooms"], "roles": roles_from(pu_exp), "screens": [], "modules": pu_exp["modules"], "countdowns": []}
write("power-user-house",
      "Two people, a heavily integrated US house shaped like the legacy house without its names or ids. Imperial, 12h. Tests: Sonos beating a bedroom Apple TV and Bravia; a bedroom lamp switch as the only wake light; template room sensors with no device paired with humidity by id; the patio sensor excluded as outdoor; the thermostat's own sensor used as the fallback only; WeatherKit and AccuWeather tie broken by platform order with RealFeel from the second; a coursework calendar as due (so the wake rule is on); Roborock with its map image; eufy cameras with event images and an Arlo doorbell (low confidence, ask); Bravia plus separate androidtv_remote devices per room with Apple TV streamers; hidden and disabled entities ignored; Flight Day's own entities (platform flightday, names containing 'Flight') never suggested.",
      h, {"location_name": "Home", "latitude": 35.0, "longitude": -80.0, "elevation": 200, "unit_system": "us_customary",
          "time_zone": "America/New_York", "country": "US", "language": "en", "version": "2026.11.1"},
      {"notify": []}, pu_exp, pu_acc)


# ---------------------------------------------------------------- bare minimum (fresh HA, no devices; CA, metric, 12h)
h = Home()
for aid, name in [("living_room", "Living Room"), ("kitchen", "Kitchen"), ("bedroom", "Bedroom")]:   # HA onboarding's default areas
    h.area(aid, name)
h.dev("dev_met", "Forecast", "Met.no", "Forecast", None)
h.ent("weather.forecast_home", "met", "dev_met", "Forecast Home", "cloudy", supported_features=3, temperature=4, temperature_unit="°C")
h.ent("calendar.personal", "local_calendar", None, "Personal", "off")
h.ent("todo.shopping_list", "shopping_list", None, "Shopping list", "0", supported_features=15)
h.ent("person.robin", "person", None, "Robin", "home", user_id="user_robin", device_trackers=[])
NONE = lambda v=None: P(v, "none")
bare_exp = {
    "home": {"name": "Home", "zone": "zone.home"},
    "rooms": [{"area": "bedroom", "kind": "bedroom"}, {"area": "kitchen", "kind": "kitchen"}, {"area": "living_room", "kind": "living"}],
    "people": {"ask": False, "list": [{"id": "robin", "person": "person.robin", "wakes": True, "notify": None}]},
    "roles": {
        "bedroom": P("bedroom", "high"), "sleep_speaker": NONE(), "alarm_speaker": P(None, "high"), "sleep_sound_on": P("screens", "high"),
        "wake_lights": NONE([]), "ring_lights": P([], "high"),
        "goodnight_off": P({"lights": "all", "switches": [], "media": "all", "except": []}, "high"),
        "thermostat": NONE(), "thermostat_sensor": NONE(), "indoor_temperature": NONE([]),
        "weather": P(["weather.forecast_home", "open_meteo"], "high"), "weather_feels_like": NONE(),
        "agenda_calendars": P(["calendar.personal"], "high"), "wake_rule_calendars": NONE([]), "wake_rule_due": P(False, "high"),
        "due": NONE([]), "vacuum": NONE(), "vacuum_map": NONE(), "cameras": NONE([]), "doorbell": NONE(), "security": NONE(),
        "tvs": NONE([]), "ai": NONE(), "hidden": P([], "high"),
    },
    "modules": MODULES(False, False, False),
    "defaults": {"time_format": "12h", "units": "metric"},
}
bare_acc = {"version": 1, "home": bare_exp["home"], "people": [person("person.robin", "robin", True, None)], "rooms": bare_exp["rooms"],
            "roles": roles_from(bare_exp), "screens": [], "modules": bare_exp["modules"], "countdowns": []}
write("bare-minimum",
      "The core with zero devices: a fresh Home Assistant (its three default areas, the default Met.no forecast, one local calendar, one person). Tests that the engine still produces a working alarm-clock dashboard: no speaker so audio falls back to the screens, no lights so dawn is visual on the screens, weather from the default forecast plus Open-Meteo, Today from the one calendar, every optional integration off.",
      h, {"location_name": "Home", "latitude": 45.42, "longitude": -75.7, "elevation": 70, "unit_system": "metric",
          "time_zone": "America/Toronto", "country": "CA", "language": "en", "version": "2026.11.1"},
      {"notify": []}, bare_exp, bare_acc)
print("wrote family-house.json, power-user-house.json, bare-minimum.json")
