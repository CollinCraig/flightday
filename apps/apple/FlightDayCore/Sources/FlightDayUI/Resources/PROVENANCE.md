# Image provenance (FlightDayUI resources)

Image provenance and attribution for the files in this folder. Full processing notes: the Flight Day asset-clearance record (FE-O5).

**`Images/earth-night.jpg`**: House track only. **Not in the public build** (FD-STORE-7, checked 2026-11-27). Nighttime globe and Space map texture: NASA / NASA Earth Observatory, *Black Marble* (2016); Joshua Stevens, using Suomi NPP VIIRS data from Miguel Román, NASA GSFC. Resized to 1920×960 and encoded as JPEG (sRGB) with metadata stripped. NASA does not endorse Flight Day.
Source: https://assets.science.nasa.gov/content/dam/science/esd/eo/images/imagerecords/144000/144898/BlackMarble_2016_01deg.jpg · SHA-256 `7f266445bf26e6c7327d0aa6ea22acc091c7ef22079f991b4ee6381ff6e45194`
Asset review (2026-11-27): include the image only if NASA Earth Observatory's published reuse terms cover this image with the credit the app shows. Checked 2026-11-27:
- Earth Observatory reuse terms: https://earthobservatory.nasa.gov/image-use-policy redirected at the time of review to the Earth Observatory home (https://science.nasa.gov/earth/earth-observatory/), which carries no reuse terms; neither does https://science.nasa.gov/earth/earth-observatory/about-the-eo/. The last published text (archived copy of 2025-12-02, https://web.archive.org/web/20251202221012/https://earthobservatory.nasa.gov/image-use-policy) reads: "Most materials published on the Earth Observatory, including images, are freely available for re-publication or re-use, including commercial purposes, except for where copyright is indicated. In those cases you must obtain the copyright holder’s permission; we usually provide links to the organization that holds the copyright. We ask that NASA’s Earth Observatory be given credit for its original materials; the only mandatory credit is NASA."
- Black Marble item page: https://science.nasa.gov/earth/earth-observatory/earth-at-night/maps/ (formerly https://earthobservatory.nasa.gov/features/NightLights/page3.php). It indicates no copyright and gives no rights or credit line.
- Credit the app shows: none. The globe and the Space map show the texture with no on-screen credit (this file is not shown in the app), so the one mandatory credit, "NASA", is not given; and the terms page itself is no longer published.
Decision: removed from the public build. This export does not include the file. Without it the globe is a plain sphere in the theme's colour and the Space map shows the theme's colour, with the orbit, home and ISS marks drawn over it.

**`apple-weather-light.png`**: Official Apple Weather attribution mark (white, @3x), used under Apple's WeatherKit attribution requirements (https://developer.apple.com/weatherkit/#attribution-requirements); not covered by the project licence.
Source: https://weatherkit.apple.com/assets/branding/en/Apple_Weather_wht_en_3X_090122.png (listed by https://weatherkit.apple.com/attribution/en), fetched 2026-11-15T00:12:49+00:00, byte-identical to this file. SHA-256 `93a85eb9dbab1b7fae43f3ad7a212a228f2f7fc0f9b45e108ee950941b822b0e`

## Background pictures (downloaded, not bundled)

These pictures are not in the app bundle. The app downloads them from the NASA Image and Video Library and keeps them in its image cache. The rule (FD, 2026-11-27): a picture is kept only when its own NASA record states NASA release and points to the NASA media usage guidelines, and credits NASA alone (no contractor, other organisation or non-NASA photographer). Each picture was checked on 2026-11-27 against its NASA record: the images-api.nasa.gov search record and the images-assets.nasa.gov `metadata.json`. NASA media are generally not subject to copyright in the United States. Under the NASA media usage guidelines, Flight Day credits NASA, and its use does not imply endorsement by NASA. NASA does not endorse Flight Day.

Artemis I Rollout is the home picture for the Ember and Console themes. Tokyo Night, Liquid Glass and Quiet open on their own theme colour, with no picture and no credit: at startup, on a change to one of them, and on a change from one of them to another. The colour is where they open, not all they show: from the next rotation (5 minutes) every theme, colour themes included, shows kept pictures from this list that match the time of day, season, weather or calendar, each with its credit; and when a Flight Day Hub shares a kept picture, every screen shows that picture. The theme colour comes back only when no kept picture matches. No other art is used.

With a hub, the device takes only a hub pick that is one of these kept pictures, and loads it from the NASA address below, never from the hub's own cached copy.

### Kept (7 of the 48 checked)

**SpaceX Crew-3 Liftoff** (`nasa:KSC-20211110-PH-KLS03_0034`): kept. Credit displayed: "SpaceX Crew-3 Liftoff — NASA/Kim Shiflett". NASA record: center KSC; photographer "NASA/Kim Shiflett". Usage terms (XMP UsageTerms): "PAO Approved for Release". Rights (XMP Rights): "For copyright and restrictions, refer to http://www.nasa.gov/multimedia/guidelines/index.html". NASA does not endorse Flight Day.
Source: https://images.nasa.gov/details/KSC-20211110-PH-KLS03_0034 · Image: https://images-assets.nasa.gov/image/KSC-20211110-PH-KLS03_0034/KSC-20211110-PH-KLS03_0034~large.jpg · Metadata: https://images-assets.nasa.gov/image/KSC-20211110-PH-KLS03_0034/metadata.json · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · Checked 2026-11-27

**SpaceX Demo-1 Liftoff** (`nasa:KSC-20190302-PH_AWG05_0009`): kept. Credit displayed: "SpaceX Demo-1 Liftoff — NASA/Tony Gray". NASA record: center KSC; photographer "NASA/Tony Gray". Usage terms (XMP UsageTerms): "PAO Approved For Release". Rights (XMP Rights): "For copyright and restrictions refer to http://www.nasa.gov/multimedia/guidelines/index.html". NASA does not endorse Flight Day.
Source: https://images.nasa.gov/details/KSC-20190302-PH_AWG05_0009 · Image: https://images-assets.nasa.gov/image/KSC-20190302-PH_AWG05_0009/KSC-20190302-PH_AWG05_0009~large.jpg · Metadata: https://images-assets.nasa.gov/image/KSC-20190302-PH_AWG05_0009/metadata.json · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · Checked 2026-11-27

**SpaceX Crew-5 Liftoff, Remote Cam #9** (`nasa:KSC-20221005-PH-KNO07_0039`): kept. Credit displayed: "SpaceX Crew-5 Liftoff, Remote Cam #9 — NASA/Kevin O'Connell & Chris Coleman". NASA record: center KSC; photographer "NASA/Kevin O'Connell & Chris Col" (cut at 32 characters; the record's XMP Credit and EXIF Artist give "NASA/Kevin O'Connell & Chris Coleman"). Usage terms (XMP UsageTerms): "PAO Approved for Release". Rights (XMP Rights): "For copyright and restrictions, refer to http://www.nasa.gov/multimedia/guidelines/index.html". NASA does not endorse Flight Day.
Source: https://images.nasa.gov/details/KSC-20221005-PH-KNO07_0039 · Image: https://images-assets.nasa.gov/image/KSC-20221005-PH-KNO07_0039/KSC-20221005-PH-KNO07_0039~large.jpg · Metadata: https://images-assets.nasa.gov/image/KSC-20221005-PH-KNO07_0039/metadata.json · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · Checked 2026-11-27

**Artemis I Prelaunch** (`nasa:NHQ202208310004`): kept. Credit displayed: "Artemis I Prelaunch — NASA/Bill Ingalls". NASA record: center HQ, Supervisor/Sr. Photographer; photographer "NASA/Bill Ingalls". Usage terms (XMP UsageTerms): "Released to Public". Rights (XMP Rights): "(NASA/Bill Ingalls) For copyright and restrictions refer to - http://www.nasa.gov/multimedia/guidelines/index.html". NASA does not endorse Flight Day.
Source: https://images.nasa.gov/details/NHQ202208310004 · Image: https://images-assets.nasa.gov/image/NHQ202208310004/NHQ202208310004~large.jpg · Metadata: https://images-assets.nasa.gov/image/NHQ202208310004/metadata.json · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · Checked 2026-11-27

**Artemis I Rollout** (`nasa:NHQ202208170016`): kept. Credit displayed: "Artemis I Rollout — NASA/Joel Kowsky". NASA record: center HQ, Photo Editor/Photographer; photographer "NASA/Joel Kowsky". Usage terms (XMP UsageTerms): "Released to Public". Rights (XMP Rights): "(NASA/Joel Kowsky) For copyright and restrictions refer to - http://www.nasa.gov/multimedia/guidelines/index.html". NASA does not endorse Flight Day.
Source: https://images.nasa.gov/details/NHQ202208170016 · Image: https://images-assets.nasa.gov/image/NHQ202208170016/NHQ202208170016~large.jpg · Metadata: https://images-assets.nasa.gov/image/NHQ202208170016/metadata.json · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · Checked 2026-11-27

**Artemis I Prelaunch** (`nasa:NHQ202209010003`): kept. Credit displayed: "Artemis I Prelaunch — NASA/Joel Kowsky". NASA record: center HQ, Photo Editor/Photographer; photographer "NASA/Joel Kowsky". Usage terms (XMP UsageTerms): "Released to Public". Rights (XMP Rights): "(NASA/Joel Kowsky) For copyright and restrictions refer to - http://www.nasa.gov/multimedia/guidelines/index.html". NASA does not endorse Flight Day.
Source: https://images.nasa.gov/details/NHQ202209010003 · Image: https://images-assets.nasa.gov/image/NHQ202209010003/NHQ202209010003~large.jpg · Metadata: https://images-assets.nasa.gov/image/NHQ202209010003/metadata.json · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · Checked 2026-11-27

**Artemis I Preflight** (`nasa:NHQ202208290006`): kept. Credit displayed: "Artemis I Preflight — NASA/Joel Kowsky". NASA record: center HQ, Photo Editor/Photographer; photographer "NASA/Joel Kowsky". Usage terms (XMP UsageTerms): "Released to Public". Rights (XMP Rights): "(NASA/Joel Kowsky) For copyright and restrictions refer to - http://www.nasa.gov/multimedia/guidelines/index.html". NASA does not endorse Flight Day.
Source: https://images.nasa.gov/details/NHQ202208290006 · Image: https://images-assets.nasa.gov/image/NHQ202208290006/NHQ202208290006~large.jpg · Metadata: https://images-assets.nasa.gov/image/NHQ202208290006/metadata.json · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · Checked 2026-11-27

### Dropped (41 of the 48 checked)

None of these is downloaded or shown. Listed by NASA id with the reason.

- `carina_nebula` · Cosmic Cliffs in the Carina Nebula: co-credit to a contractor or other organisation ("NASA ESA CSA STScI"); its rights field points to http://hubblesite.org/copyright/, not the NASA media guidelines
- `iss072e159172` · The aurora borealis blankets the Earth: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss066e146457` · Aurora over the limb of Earth: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss042e033478` · Aurora and airglow from orbit: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss072e451060` · A red and green aurora borealis above Canada's Gulf of St. Lawrence: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss043e125478` · Airglow over Earth at night: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "Terry Virts")
- `iss045e107821` · City lights beneath the airglow: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss070e062746` · Night lights from the station: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss073e0685684` · The city lights of New Delhi, India, underneath a starry night sky: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss042e037793` · Moonrise over the night side: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss072e487315` · An orbital sunrise above Namibia in Africa: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss065e013242` · Orbital sunrise: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss066e091822` · First light on the atmosphere: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss071e439624` · An orbital sunrise colorfully illuminates the Earth's atmosphere: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss066e109851` · Sunrise over the terminator: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss044e059041` · Sunrise from the station: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "Scott Kelly")
- `iss073e0814407` · Hurricane Humberto is seen in the Atlantic Ocean: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss073e0766948` · Hurricane Gabrielle is seen in the Atlantic Ocean: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss017e010706` · Hurricane Bertha taken by the Expedition 17 Crew: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss073e0281502` · Storm system from orbit: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss074e0573450` · A mesoscale low‑pressure system spins in the South Pacific Ocean: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `PIA12348` · The Milky Way’s centre in three lights: co-credit to a contractor or other organisation ("NASA/JPL-Caltech/ESA/CXC/STScI")
- `PIA13932` · Stars gather in downtown Milky Way: co-credit to a contractor or other organisation ("NASA/JPL-Caltech")
- `art002e021278` · A Breathtaking Earthset from Orion: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss008e17326` · Snow-capped volcano from orbit: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss018e005353` · Winter mountains from orbit: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss030e162344` · Cloud vortices over the ocean: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `PIA06193` · The greatest Saturn portrait: co-credit to a contractor or other organisation ("NASA/JPL/Space Science Institute")
- `SLS_MAF_20260401_ArtemisIILaunch_05` · Artemis II launch: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (credit "NASA/Michael DeMocker")
- `SLS_MAF_20260401_ArtemisIILaunch_03` · Artemis II launch: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (credit "NASA/Michael DeMocker")
- `SLS_MAF_20260401_ArtemisIILaunch_04` · Artemis II launch: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (credit "NASA/Michael DeMocker")
- `SLS_MAF_20260401_ArtemisIILaunch_01` · Artemis II launch: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (credit "NASA/Michael DeMocker")
- `PIA26077` · NASA's Juno Mission Images Jupiter's Belts and Zones: third-party processing credit under a Creative Commons licence ("Image data: NASA/JPL-Caltech/SwRI/MSSS Image processing by Tanya Oleksuik CC BY NC SA 3.0")
- `PIA25015` · Juno Captures Moon Shadow on Jupiter: third-party processing credit under a Creative Commons licence ("Image data: NASA/JPL-Caltech/SwRI/MSSS Image processing by Thomas Thomopoulos © CC BY")
- `PIA24937` · A Picture Postcard From Curiosity's Navcams: co-credit to a contractor or other organisation ("NASA/JPL-Caltech")
- `PIA26680` · Curiosity Sends a Postcard From Mount Sharp’s Boxwork Region: co-credit to a contractor or other organisation ("NASA/JPL-Caltech")
- `iss028e007274` · Orbital sunset: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `s132e013215` · Flyaround view of ISS after undocking: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss066e081189` · The station above Earth: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `iss066e080300` · International Space Station: no rights statement, no usage terms and no NASA media-guidelines reference in the NASA record (center JSC, credit "NASA")
- `PIA11707` · Pluto’s heart: co-credit to a contractor or other organisation ("NASA/Johns Hopkins University Applied Physics Laboratory/Southwest Research Institute")

## Launch pictures (Launch Library)

Public track (FD-STORE-7): launches are text only. No Launch Library picture (launch, rocket or event) is kept, so none is shown on the dashboard, Apple TV, Ambient, Top Shelf, widgets or as a launch-day backdrop. Webcast thumbnails are never fetched by the app; a provider's player shows its own.

House track: a launch picture is shown only when its own image record carries a licence that permits display and a credit, the app shows both with the picture ("Rocket · Mission — Photographer · CC BY 4.0"), and the theme is a picture theme (never a colour theme). Permitted licences: NASA Image and Media Guidelines, CC0 1.0, CC BY 2.0, 3.0 and 4.0, CC BY-SA 2.0, 3.0, 4.0 and 3.0 IGO (checked 2026-11-27 against https://ll.thespacedevs.com/2.3.0/config/image_licenses/). Anything else gives no picture.

## Picture of the day (NASA APOD)

Public track (FD-STORE-7): none. The public build makes no request to NASA's picture-of-the-day service, shows no picture of the day (rotation, Ambient, Briefing, widgets, Top Shelf, watch) and sends no NASA API key. The House track keeps it.

## Video wallpaper packs

Public track: a pack plays only while the current pack index lists it at the cached version. A pack dropped from the index, or an empty index, plays nothing: cached clips and posters are ignored and the wallpaper shows its own scenes.

## Guard records

```json
{
  "schema": "flightday.asset-provenance/v1",
  "assets": [
    {
      "asset": "earth-night.jpg",
      "sha256": "7f266445bf26e6c7327d0aa6ea22acc091c7ef22079f991b4ee6381ff6e45194",
      "source_url": "https://assets.science.nasa.gov/content/dam/science/esd/eo/images/imagerecords/144000/144898/BlackMarble_2016_01deg.jpg",
      "terms_url": "https://www.nasa.gov/nasa-brand-center/images-and-media/",
      "licence": "NASA public domain (United States); NASA media usage guidelines",
      "credit": "NASA / NASA Earth Observatory; Joshua Stevens; Suomi NPP VIIRS data from Miguel Román, NASA GSFC",
      "fetched_utc": "2026-11-14T22:13:41.109741+00:00"
    },
    {
      "asset": "apple-weather-light.png",
      "sha256": "93a85eb9dbab1b7fae43f3ad7a212a228f2f7fc0f9b45e108ee950941b822b0e",
      "source_url": "https://weatherkit.apple.com/assets/branding/en/Apple_Weather_wht_en_3X_090122.png",
      "terms_url": "https://developer.apple.com/weatherkit/#attribution-requirements",
      "licence": "Apple Weather attribution mark, used under Apple's WeatherKit attribution requirements; not covered by the project licence",
      "credit": "Apple Inc.",
      "fetched_utc": "2026-11-15T00:12:49+00:00",
      "note": "Official Apple Weather mark (white, @3x) listed by https://weatherkit.apple.com/attribution/en; re-fetched and verified byte-identical to the bundled file."
    }
  ]
}
```
