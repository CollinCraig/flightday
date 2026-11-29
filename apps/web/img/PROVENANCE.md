# Image provenance (web/img)

Image provenance and attribution for the files in this folder. Full processing notes: the Flight Day asset-clearance record (FE-O5).

**`earth-day.jpg`**: Daytime globe texture. NASA / NASA Earth Observatory, *Blue Marble: Next Generation* (December 2004), by Reto Stöckli. Public-domain NASA imagery (United States), resized to 2048×1024 and metadata stripped. NASA does not endorse Flight Day.
Source: https://assets.science.nasa.gov/content/dam/science/esd/eo/images/bmng/bmng-topography-bathymetry/december/world.topo.bathy.200412.3x5400x2700.jpg · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · SHA-256 `9b89238783cd170f558e8272e68fbd8bd14ab1c1f0256f8246c79a8c035a856d`

**`earth-night.webp`**: Nighttime globe and Space map texture. NASA / NASA Earth Observatory, *Black Marble* (2016); Joshua Stevens, using Suomi NPP VIIRS data from Miguel Román, NASA GSFC. Public-domain NASA imagery (United States), resized to 1920×960 and encoded as WebP with metadata stripped. NASA does not endorse Flight Day.
Source: https://assets.science.nasa.gov/content/dam/science/esd/eo/images/imagerecords/144000/144898/BlackMarble_2016_01deg.jpg · Terms: https://www.nasa.gov/nasa-brand-center/images-and-media/ · SHA-256 `b7a293fcb0c36a028fae34757fd1ec814affabfb886639b71a8eb9cd2332f938`

**`apple-weather-light.png`**: Official Apple Weather attribution mark (white, @3x), used under Apple's WeatherKit attribution requirements (https://developer.apple.com/weatherkit/#attribution-requirements); not covered by the project licence.
Source: https://weatherkit.apple.com/assets/branding/en/Apple_Weather_wht_en_3X_090122.png (listed by https://weatherkit.apple.com/attribution/en), fetched 2026-11-15T00:12:49+00:00, byte-identical to this file. SHA-256 `93a85eb9dbab1b7fae43f3ad7a212a228f2f7fc0f9b45e108ee950941b822b0e`

## Guard records

```json
{
  "schema": "flightday.asset-provenance/v1",
  "assets": [
    {
      "asset": "earth-day.jpg",
      "sha256": "9b89238783cd170f558e8272e68fbd8bd14ab1c1f0256f8246c79a8c035a856d",
      "source_url": "https://assets.science.nasa.gov/content/dam/science/esd/eo/images/bmng/bmng-topography-bathymetry/december/world.topo.bathy.200412.3x5400x2700.jpg",
      "terms_url": "https://www.nasa.gov/nasa-brand-center/images-and-media/",
      "licence": "NASA public domain (United States); NASA media usage guidelines",
      "credit": "NASA / NASA Earth Observatory; Reto Stöckli",
      "fetched_utc": "2026-11-14T21:59:00.653800+00:00"
    },
    {
      "asset": "earth-night.webp",
      "sha256": "b7a293fcb0c36a028fae34757fd1ec814affabfb886639b71a8eb9cd2332f938",
      "source_url": "https://assets.science.nasa.gov/content/dam/science/esd/eo/images/imagerecords/144000/144898/BlackMarble_2016_01deg.jpg",
      "terms_url": "https://www.nasa.gov/nasa-brand-center/images-and-media/",
      "licence": "NASA public domain (United States); NASA media usage guidelines",
      "credit": "NASA / NASA Earth Observatory; Joshua Stevens; Suomi NPP VIIRS data from Miguel Román, NASA GSFC",
      "fetched_utc": "2026-11-14T22:06:54.803672+00:00"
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

## Generated wallpaper derivatives

These generated posters use the same pinned NASA texture or HYG data described in the wallpaper source record. Fetch timestamps refer to the upstream inputs; image SHA-256 values refer to the generated outputs. Purely original sky/weather posters have adjacent ORIGINALS.json records.

```json
{
  "schema": "flightday.asset-provenance/v1",
  "assets": [
    {
      "asset": "js/wallpaper/earth.webp",
      "sha256": "2bba0e48a919223e07c5d9ce2b266b17a95132620cef2984d43a31d80e01a55e",
      "source_url": "https://assets.science.nasa.gov/content/dam/science/esd/eo/images/bmng/bmng-topography-bathymetry/december/world.topo.bathy.200412.3x5400x2700.jpg",
      "terms_url": "https://www.nasa.gov/nasa-brand-center/images-and-media/",
      "licence": "NASA public domain (United States); NASA media usage guidelines",
      "credit": "Generated Flight Day scene; NASA / NASA Earth Observatory; Reto St\u00f6ckli",
      "fetched_utc": "2026-11-14T21:59:00.653800+00:00",
      "derivation": "Original generated globe poster using the existing NASA Blue Marble texture; source fetch time inherited from that texture record. Processing documented in apps/web/js/wallpaper/PROVENANCE.md."
    },
    {
      "asset": "js/wallpaper/stars.webp",
      "sha256": "588f5c35078386a32a211f2b49d1254ee9abab84c022fe3071344cc23a719108",
      "source_url": "https://raw.githubusercontent.com/astronexus/HYG-Database/c7f7f883fe678cc7680169a50ccd7dcc49b060ce/hyg/CURRENT/hygdata_v41.csv",
      "terms_url": "https://raw.githubusercontent.com/astronexus/HYG-Database/c7f7f883fe678cc7680169a50ccd7dcc49b060ce/hyg/CURRENT/LICENSE",
      "licence": "CC-BY-SA-4.0 (HYG data adaptation and generated derivative)",
      "credit": "Generated Flight Day star field; HYG database by David Nash (astronexus), CC BY-SA 4.0",
      "fetched_utc": "2026-11-15T00:23:31.343Z",
      "derivation": "Generated scene poster from the pinned HYG 4.1 subset. fetched_utc is the documented upstream data fetch; this asset is a generated derivative, not a downloaded photograph. Processing documented in apps/web/js/wallpaper/PROVENANCE.md."
    }
  ]
}
```
