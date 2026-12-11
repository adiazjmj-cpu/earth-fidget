# Earth Fidget

A globe in your pocket. Spin the eretz around to relax; dive into a
passive geography lesson while your hands are busy eating, with
Autopilot; or hit the ground running with a global flag quiz that
adapts to your performance.

**Get the app:** https://apps.apple.com/us/app/earth-fidget/id6844680859

This repository is the full Swift source, published as a **template to
remix with credit** under the Apache License 2.0 (see `LICENSE` and
`NOTICE`).

## What it does

- Spin, pinch, and pan a 3D Earth with soft haptic rumble and ripples
- Tap any country to learn it; full country names, never abbreviated
- Flag quiz with a cycle-based learning system and passport stamps
- Autopilot: the Earth flies from country to country on its own
- Country names in 50 locales from a built-in CSV, no translation API
- Liquid Glass on iOS 26+, frosted fallback on iOS 17+
- Optional thin AdMob banner (non-personalized, restricted data
  processing, no ATT/IDFA) with a one-time Remove Ads purchase

## Data sources (precise)

- **Earth texture:** NASA Blue Marble Next Generation, July 2004 base
  map, MODIS instrument on NASA's Terra satellite, cloud-free
  composite. Shipped texture is 4096x2048 equirectangular, downscaled
  from the 5400x2700 source (about 9.8 km per pixel at the equator).
  Public domain, credit NASA Earth Observatory.
- **Borders:** Natural Earth 10m (1:10,000,000 scale) v5.1.2,
  `ne_10m_admin_0_countries`, rendered as 3D lines. Public domain.
- **Milky Way backdrop:** Solar System Scope 8K texture, CC BY 4.0.
  Default runtime texture is 4096x2048; full 8K via Settings toggle.

## Build it

1. Open `GlobeApp.xcodeproj` in Xcode (iOS 17+ target, iPhone + iPad).
2. Select your own development team in Signing & Capabilities
   (the template ships with no team set).
3. Change the bundle identifier from `app.globe.fidget` to your own.
4. Ads: the template uses Google's public test AdMob IDs. Replace
   `appID`/`bannerUnitID` in `GlobeApp/AdBanner.swift` and
   `GADApplicationIdentifier` in `GlobeApp/Info.plist` with your own,
   or remove the banner entirely.
5. Build and run on a real device to feel the rumble.

## Remix ideas

- Other planets or moons (Mars, the Moon) with the same fidget feel
- Historical borders, or borders from another era
- Capitals, languages, currencies, or anthems quiz modes
- A kids' mode, a classroom mode, a smartwatch version
- Night lights, clouds, or live weather overlays

## License

Apache License 2.0 — use it, remix it, ship it commercially, **with
credit**. Keep the `LICENSE` and `NOTICE` files, mark your changes,
and credit the data sources above. The Earth Fidget name, App Store
listing, and icon identity remain the author's; please use your own
name and icon for your remix.
