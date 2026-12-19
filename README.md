# IPTV Player

Flutter Android IPTV client using MediaKit/libmpv for embedded playback. It includes Xtream Codes authentication, Live TV channel categories, MPEG-TS and HLS playback through the native media backend, VOD and series browsing, EPG lookup when the provider exposes it, search, favourites, recent live channels, multiple saved Xtream accounts, and a low-buffer playback profile.

## Build

1. Create a GitHub repository and upload the contents of this folder to its root.
2. Open the **Actions** tab. The workflow runs on `push` or can be started with `workflow_dispatch`.
3. Download `iptv-player-release-apk` from the completed workflow artifacts.

The workflow generates the Android platform with `flutter create --platforms=android .`, applies required Android manifest settings, builds a release APK, and uploads it.

## Important playback notes

- MPEG-TS support is provided by MediaKit/libmpv. Hardware/GPU acceleration is enabled by the video backend where the device supports it.
- The default low-buffer profile reduces local buffering; it cannot guarantee zero delay. Actual latency depends on the provider's encoder, stream segmenting, server live-edge configuration, network quality, and device. Low buffering can increase interruptions on unstable connections.
- EPG, VOD, series and catch-up data depend on the provider's Xtream API implementation. The app only displays data actually returned by the provider.
- Plain HTTP servers are allowed for compatibility with IPTV providers. Prefer HTTPS because credentials and stream traffic on HTTP are not encrypted in transit.
- Saved Xtream credentials are stored locally using shared preferences in this starter build. They are not encrypted at rest; avoid using a shared device.
- Use only streams and subscriptions you are authorized to access.
