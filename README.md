# Plane Radar

A small Mac app that shows live planes around you on a 3D globe.

<img src="screenshot.png" width="380" alt="Plane Radar showing 25 planes around London Heathrow on a dotted blue globe, with the nearest one in orange">

- Each plane floats at its real height (scaled) and points the way it is flying.
- Click a plane to lock onto it. Press Esc or Unlock to follow the nearest one again.
- Drag to turn and tilt the globe. Pinch on the trackpad to zoom. Pick a range of 10 to 100 nautical miles.
- Switch between the 3D globe and a flat 2D map. A recenter button appears once you have moved the view.
- New positions arrive every 5 seconds, and planes glide in between.
- Press the bell to get a Mac notification when a plane comes within 10 nautical miles. The app has to be open.

## Build

You need macOS 15 or later and Apple's command line tools (`xcode-select --install`). There is nothing else to install.

```bash
git clone https://github.com/GhostPixel404/plane-radar.git
cd plane-radar
./build.sh
open "../Plane Radar.app"
```

The app is created next to the `plane-radar` folder.

## Set your location

It starts at London Heathrow. Set your own latitude and longitude, then reopen the app:

```bash
defaults write local.planeradar lat -float 40.64
defaults write local.planeradar lon -float -73.78
```

Your location is stored on your Mac and sent to adsb.fi to look up nearby planes.

## Flight data

Data comes from [adsb.fi](https://adsb.fi), which is for personal, non-commercial use. Not for navigation.
