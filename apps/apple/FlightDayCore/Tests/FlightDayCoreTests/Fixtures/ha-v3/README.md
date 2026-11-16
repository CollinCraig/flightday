Spec-recorded fixtures for HA-API-V3.md sections 4-7 and FE-H8a. Authored from the binding contract, not captured from production or staging. All names, ids, device states and locations are synthetic/public. No live token or household address. Used through the same FlightDayWire interface as the real WebSocket.

control-reads.json records §1.4 root BrowseMedia, favourites/root fallback, truncation, authenticated HA proxy paths, string room IDs and no-adapter results. config.screens[].tv is required-nullable; all semantic weekday keys use mon…sun.

screen-rotate.json records §1.2/§5.2 rotation with an empty request and a synthetic access token; no live credential. FE-A6 owns scheduling and persistence.
