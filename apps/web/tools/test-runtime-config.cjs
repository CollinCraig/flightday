/* Fictional mapping for offline regression tests. */
module.exports = {
  "version": 1,
  "home": {
    "name": "Demo home",
    "zone": "zone.home",
    "latitude": 40,
    "longitude": -100
  },
  "people": [
    {
      "id": "sam",
      "person": "person.sam",
      "legacy_key": "sam",
      "private_sources": [
        "calendar.demo_school",
        "calendar.sam"
      ],
      "builder_desk": true,
      "notify": null,
      "wakes": true
    },
    {
      "id": "riley",
      "person": "person.riley",
      "legacy_key": "partner",
      "private_sources": [],
      "builder_desk": false,
      "notify": null,
      "wakes": true
    }
  ],
  "rooms": [
    {
      "area": "bathroom",
      "kind": "other"
    },
    {
      "area": "bathroom_2",
      "kind": "other"
    },
    {
      "area": "bedroom",
      "kind": "bedroom"
    },
    {
      "area": "bedroom_2",
      "kind": "other"
    },
    {
      "area": "kitchen",
      "kind": "other"
    },
    {
      "area": "kitchen_2",
      "kind": "other"
    },
    {
      "area": "living_room",
      "kind": "living"
    },
    {
      "area": "office",
      "kind": "other"
    },
    {
      "area": "office_2",
      "kind": "other"
    },
    {
      "area": "patio",
      "kind": "other"
    }
  ],
  "roles": {
    "bedroom": "bedroom",
    "sleep_speaker": "media_player.demo_sleep_speaker",
    "alarm_speaker": null,
    "sleep_sound_on": "screen:scr_tvbed",
    "wake_lights": [
      "light.demo_kitchen_island_1",
      "light.demo_kitchen_island_2",
      "light.demo_kitchen_table"
    ],
    "ring_lights": [
      "switch.demo_bed_lamp"
    ],
    "goodnight_off": {
      "lights": "all",
      "switches": [
        "switch.demo_living_lamp",
        "switch.demo_bed_lamp",
        "switch.demo_demo_office_lamp",
        "switch.demo_patio_lights_1",
        "switch.demo_patio_window",
        "switch.demo_patio_accs_fan"
      ],
      "media": "all",
      "except": []
    },
    "thermostat": "climate.demo_thermostat",
    "thermostat_sensor": "sensor.demo_indoor_temperature",
    "indoor_temperature": [
      {
        "temperature": "sensor.demo_homepod_office_temperature",
        "humidity": "sensor.demo_homepod_office_humidity",
        "area": "office",
        "weight": 1
      },
      {
        "temperature": "sensor.demo_homepod_kitchen_temperature",
        "humidity": "sensor.demo_homepod_kitchen_humidity",
        "area": "kitchen",
        "weight": 0.5
      },
      {
        "temperature": "sensor.demo_homepod_bathroom_temperature",
        "humidity": "sensor.demo_homepod_bathroom_humidity",
        "area": "bathroom",
        "weight": 0.25
      },
      {
        "temperature": "sensor.demo_homepod_porch_temperature",
        "humidity": "sensor.demo_homepod_porch_humidity",
        "area": "porch",
        "weight": 0
      }
    ],
    "weather": [
      "weather.demo_weather",
      "weather.demo_apple_weather",
      "open_meteo"
    ],
    "weather_feels_like": "sensor.demo_weather_realfeel_temperature",
    "agenda_calendars": [
      "calendar.sam",
      "calendar.demo_shared"
    ],
    "wake_rule_calendars": [
      "calendar.sam",
      "calendar.demo_shared"
    ],
    "wake_rule_due": true,
    "due": [
      "calendar.demo_school"
    ],
    "vacuum": "vacuum.demo_robot",
    "vacuum_map": "image.demo_robot_map_0",
    "cameras": [
      {
        "entity": "camera.porch",
        "slot": "front",
        "last_event": "image.porch_last_event",
        "battery": true
      },
      {
        "entity": "camera.living_room",
        "slot": "indoor",
        "last_event": "image.living_room_last_event",
        "battery": true
      }
    ],
    "doorbell": null,
    "security": "alarm_control_panel.florida_security_mode",
    "tvs": [
      {
        "media_player": "media_player.demo_living_room_tv",
        "remote": "remote.demo_living_room_tv",
        "streamer": "media_player.demo_living_room_apple_tv",
        "area": "living_room",
        "extras": [
          "bravia_picture_off",
          "bring_to_front"
        ]
      },
      {
        "media_player": "media_player.demo_bedroom_tv",
        "remote": "remote.demo_bedroom_tv",
        "streamer": "media_player.demo_bedroom_apple_tv",
        "area": "bedroom",
        "extras": [
          "bravia_picture_off",
          "bring_to_front"
        ]
      }
    ],
    "ai": null,
    "hidden": [
      "switch.demo_plug"
    ]
  },
  "screens": [
    {
      "id": "scr_panel",
      "name": "Wall panel",
      "kind": "panel",
      "platform": "android",
      "area": null,
      "night": "dark",
      "alarm": true,
      "control": "house",
      "wakes_person": null,
      "legacy_id": "panel"
    },
    {
      "id": "scr_tvbed",
      "name": "Bedroom TV",
      "kind": "tv",
      "platform": "android_tv",
      "area": "bedroom",
      "night": "dark",
      "alarm": true,
      "control": "house",
      "wakes_person": null,
      "legacy_id": "demo-bedroom-screen"
    },
    {
      "id": "scr_tvliving",
      "name": "Living room TV",
      "kind": "tv",
      "platform": "android_tv",
      "area": "living_room",
      "night": "dark",
      "alarm": false,
      "control": "house",
      "wakes_person": null,
      "legacy_id": "demo-living-screen"
    }
  ],
  "modules": {
    "launch_alarm": true,
    "goodnight": true,
    "comfort_schedule": true,
    "smart_comfort": true,
    "space": true,
    "cameras": true,
    "vacuum": true,
    "countdowns": true,
    "builder_desk": true,
    "ai_brief": true,
    "flight_plan": false,
    "weather": true,
    "room_sensors": true,
    "house_check": true,
    "learning": true
  },
  "countdowns": [
    {
      "id": "cd_part107",
      "title": "Sample event",
      "date": "2027-01-04",
      "show": [
        "briefing",
        "night"
      ]
    }
  ]
};
