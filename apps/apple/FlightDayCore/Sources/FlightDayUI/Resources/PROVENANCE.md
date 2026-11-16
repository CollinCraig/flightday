# Image provenance (FlightDayUI resources)

Image provenance and attribution for the files in this folder. Full processing notes: the Flight Day asset-clearance record (FE-O5).

**`Images/earth-night.jpg`**: Nighttime globe and Space map texture. NASA / NASA Earth Observatory, *Black Marble* (2016); Joshua Stevens, using Suomi NPP VIIRS data from Miguel Román, NASA GSFC. Public-domain NASA imagery (United States), resized to 1920×960 and encoded as JPEG (sRGB) with metadata stripped. NASA does not endorse Flight Day.
Source: https://assets.science.nasa.gov/content/dam/science/esd/eo/images/imagerecords/144000/144898/BlackMarble_2016_01deg.jpg · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · SHA-256 `7f266445bf26e6c7327d0aa6ea22acc091c7ef22079f991b4ee6381ff6e45194`

**`apple-weather-light.png`**: Official Apple Weather attribution mark (white, @3x), used under Apple's WeatherKit attribution requirements (https://developer.apple.com/weatherkit/#attribution-requirements); not covered by the project licence.
Source: https://weatherkit.apple.com/assets/branding/en/Apple_Weather_wht_en_3X_090122.png (listed by https://weatherkit.apple.com/attribution/en), fetched 2026-11-15T00:12:49+00:00, byte-identical to this file. SHA-256 `93a85eb9dbab1b7fae43f3ad7a212a228f2f7fc0f9b45e108ee950941b822b0e`

## Guard records

```json
{
  "schema": "flightday.asset-provenance/v1",
  "assets": [
    {
      "asset": "Images/earth-night.jpg",
      "sha256": "7f266445bf26e6c7327d0aa6ea22acc091c7ef22079f991b4ee6381ff6e45194",
      "source_url": "https://assets.science.nasa.gov/content/dam/science/esd/eo/images/imagerecords/144000/144898/BlackMarble_2016_01deg.jpg",
      "terms_url": "https://www.nasa.gov/nasa-brand-center/images-and-media/",
      "licence": "NASA public domain (United States); NASA media usage guidelines",
      "credit": "NASA / NASA Earth Observatory; Joshua Stevens; Suomi NPP VIIRS data from Miguel Rom\u00e1n, NASA GSFC",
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
