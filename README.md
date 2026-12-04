# Pudim

A music player for [Jellyfin](https://jellyfin.org), built with Flutter for Android, Windows, macOS, Linux, iOS and the web.
It aims for the feel of a modern streaming app: a home page with shelves, fast search, a full-screen "now playing",
synced lyrics, offline downloads, and an optional extras server for social features.

The interface is available in **Portuguese (Brazil)**, **English**, **Spanish**, **French**, **German**, **Italian**,
**Dutch**, **Swedish**, **Polish**, **Turkish**, **Russian**, **Ukrainian**, **Japanese**, **Korean** and
**Simplified Chinese**. It follows the device language (falling back to Portuguese) and can be changed in Settings. See [Translations](#translations) to add another language.

## Features

**Works with any Jellyfin server**

- Home with quick picks, recently played, most played albums and artists, recently added and your playlists
- Library with sorting and filtering; album, artist and playlist pages; liked songs
- Search across songs, albums, artists and playlists
- Queue with drag to reorder (also between "Next in queue" and "Next from"), swipe to remove with undo, clear,
  save as playlist, shuffle, repeat, autoplay (Jellyfin instant mix) and "Smart Shuffle" recommendations
- Artist radio and instant mixes; a radio opens as a page with its songs before you play it
- Synced lyrics (from Jellyfin), full screen or in the side panel. The visualizer screen shows them on half of the
  screen, scrollable, while the effects follow the music: each track is analysed on the device (loudness, bass,
  beats), with an optional live mode on Android
- Offline downloads of albums and playlists, with automatic offline mode when the connection drops. On Android they
  run in the background with a progress notification (pause, resume, cancel), keep going with the app closed and
  after a reboot, and can be limited to Wi-Fi. Download quality: original or AAC 320/256/192/128 kbps
- Storage screen: space per album and playlist, remove with undo, remove all, clear caches
- Create, edit and add to playlists; favorites
- Gapless playback and streaming quality per connection (original or transcoded, separate for Wi-Fi and mobile data)
- Sound settings: normalization by track, album or automatic (Jellyfin's analysis) with pre-amp; equalizer with
  presets, custom curves and saved profiles, bass boost and surround on Android; equalizer and bass boost on Windows
  and Linux (not available on iOS and macOS)
- Sleep timer (minutes or end of track, with fade out) and podcast playback speed
- Playback reporting to Jellyfin (play counts, resume, "recently played")
- OS media controls: Android notification and lock screen, Windows media keys and overlay (SMTC)
- Android home-screen widget
- Android Auto and CarPlay: browse your library and play from the car (see [In the car](#in-the-car))
- Voice: "Ok Google, play … on Pudim" in the car and on the phone
- Chromecast: cast from phone or desktop to any Google Cast device on the same Wi-Fi
- Sign in with password or Quick Connect; finds Jellyfin servers on your network, completes partial addresses and
  explains what went wrong when a server can't be reached
- Several accounts and servers saved on the device, switch in one tap
- Separate local and remote server addresses (uses the local one when it answers)
- Desktop layout with three columns and keyboard shortcuts; phone layout with bottom navigation and mini player
- Accessibility: screen reader labels and actions (TalkBack, VoiceOver), layouts that grow with large text, AA
  contrast in every theme
- Fast start: opens from the device's copy and refreshes in the background
- Diagnostics you can share from Settings > About, with addresses, names and tokens removed

**With the optional extras server** (hidden in the app when not configured)

- Chat between accounts on the same server, sharing songs, albums and playlists
- Jam: listen together on one shared queue
- Blend: a shared playlist with a taste match score
- Collaborative playlists ("added by" on each song)
- Auto mixes: weekly discovery, release radar, daylist
- "If you like X" and "X radio" mixes every day from artists you play, "Fans also like" on artist and album pages
  (library artists first, then similar artists to discover and download)
- Yearly recap with shareable cards
- Concerts, podcasts and Last.fm scrobbling
- Requesting downloads into the library and automatic app updates

The extras server is a separate service that speaks the `/api/player/*` HTTP API and authenticates with the same
Jellyfin token. The open-source implementation is **[pudim-server](https://github.com/thiago-slb/pudim-server)**
(GPL-3.0, Python, Docker image included); it covers everything above except downloads into the library and weekly
discovery, which depend on a separate download pipeline. The app is a complete Jellyfin player without it.

## In the car

**Android Auto** shows four tabs:

- **Home**: shuffle your liked songs, recently played, your "made for you" mixes and recent albums
- **Made for you**: the generated playlists (daylist, weekly discovery, release radar, weekly mix, Blends, "If you
  like X" and "X radio")
- **Playlists**: all your playlists
- **Library**: liked songs, favorite artists, all artists, recent albums, genres and downloaded songs

Albums, playlists, genres and liked songs start with a **Shuffle** row; artists have **Shuffle** and **Radio**
(Jellyfin's instant mix). The search screen groups results under Artists, Albums, Playlists and Songs. The player
shows the queue ("Up next") and Like, Shuffle and Repeat buttons. When you are signed out, the server does not
answer or nothing matches, the car shows a message instead of staying silent. If Android Auto starts the app in
the background, your saved sign-in is used: you stay signed in until you sign out.

**Voice.** Say "Ok Google, play … on Pudim" in the car, or ask Google Assistant on the phone. Requests work in
English and Portuguese. Some examples:

| Say | Plays |
|---|---|
| "Play Dream Theater on Pudim" | Dream Theater, shuffled (an exact name wins: artist, then album, playlist, genre, song) |
| "Play the album Images and Words on Pudim" | The album, in order |
| "Play Pull Me Under by Dream Theater on Pudim" | That song, then similar songs |
| "Play my playlist Road Trip on Pudim" / "Toca minha playlist Viagem no Pudim" | The playlist |
| "Play my liked songs on Pudim" / "Toca minhas curtidas no Pudim" | Liked songs, shuffled |
| "Play new music on Pudim" / "Toca os lançamentos no Pudim" | Release radar (or the latest albums) |
| "Play my mix on Pudim" / "Toca feito para mim no Pudim" | Your first "made for you" playlist |
| "Play something like Djavan on Pudim" / "Toca rádio de Djavan no Pudim" | Djavan's radio from the extras server (similar artists from your library), otherwise an instant mix |
| "Play artists like Alcest on Pudim" / "Toca artistas parecidos com Pitty no Pudim" | The same radio |
| "Shuffle Pink Floyd on Pudim" | Pink Floyd, shuffled |
| "Play rock on Pudim" | The genre, shuffled |
| "Play relaxing music on Pudim" / "Toca música relaxante no Pudim" | Matching genres from your library |
| "Play music from the 90s on Pudim" / "Toca músicas dos anos 80 no Pudim" | Songs from that decade (album year) |
| "Play music on Pudim" | Picks up where you left off, otherwise your liked songs |

Next, previous, pause, resume, shuffle and repeat work by voice as with any media app. Accents and capitals do
not matter. Tip: Google may hear "Pudim" as something else; say it **POO-dim**.

## Comparison with other Jellyfin music clients

✅ yes · ❌ no · ◐ partial (see notes) · ? not documented by the project (not necessarily missing)

| | **Pudim** | Finamp | Feishin | Symfonium | Manet | Jellify | Supersonic | Jellyfin Web |
|---|---|---|---|---|---|---|---|---|
| License | GPL-3.0 | MPL-2.0 | GPL-3.0 | Proprietary | Proprietary | MIT | GPL-3.0 | GPL-2.0 |
| Price | Free | Free | Free | Paid | Free + IAP | Free | Free | Free |
| Android | ✅ | ✅ | ❌ | ✅ | ❌ | ✅ | ❌ | ◐¹ |
| iOS | ◐² | ✅ | ❌ | ❌ | ✅ | ✅ | ❌ | ◐¹ |
| Windows | ✅ | ✅ | ✅ | ❌ | ❌ | ❌ | ✅ | ◐¹ |
| macOS | ◐² | ✅ | ✅ | ❌ | ✅ | ❌ | ✅ | ◐¹ |
| Linux | ◐² | ✅ | ✅ | ❌ | ❌ | ❌ | ✅ | ◐¹ |
| Web | ◐² | ❌ | ✅ | ❌ | ❌ | ❌ | ❌ | ✅ |
| Offline downloads | ✅ | ✅ | ? | ✅ | ✅ | ✅ | ◐³ | ❌ |
| Gapless playback | ✅ | ✅ | ✅⁴ | ✅ | ? | ✅ | ✅ | ◐⁵ |
| ReplayGain / normalization | ✅ | ✅ | ✅ | ✅ | ✅ | ✅⁶ | ✅ | ✅ |
| Streaming quality / transcoding | ✅ | ✅ | ✅ | ✅ | ◐ | ✅ | ? | ? |
| Synced lyrics | ✅ | ✅ | ✅ | ✅ | ✅ | ? | ◐⁷ | ◐⁷ |
| Sleep timer | ✅ | ✅ | ✅ | ✅ | ? | ? | ? | ? |
| Playback speed | ✅ | ✅ | ✅ | ✅ | ? | ? | ? | ? |
| Android Auto | ✅ | ✅ | ❌ | ✅ | ❌ | ✅ | ❌ | ? |
| CarPlay | ✅¹⁸ | ✅ | ❌ | ❌ | ✅ | ✅ | ❌ | ? |
| Chromecast / casting | ◐¹⁹ | ◐⁸ | ◐⁹ | ✅ | ? | ◐¹⁰ | ◐⁹ | ✅ |
| Quick Connect login | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ? | ✅ |
| Instant mix / radio | ✅ | ✅ | ✅ | ✅ | ? | ✅ | ◐¹¹ | ✅ |
| Multiple servers | ✅ | ? | ✅ | ✅ | ? | ? | ✅ | ❌ |
| Android home-screen widget | ✅ | ? | ❌ | ✅ | ❌ | ? | ❌ | ❌ |
| Automatic app updates | ◐²⁰ | ◐²¹ | ✅ | ◐²¹ | ◐²¹ | ◐²¹ | ? | ✅ |
| Last.fm scrobbling | ◐¹² | ? | ◐¹³ | ? | ◐¹³ | ◐¹³ | ? | ? |
| Auto mixes / smart playlists | ◐¹² | ◐¹⁴ | ◐¹⁵ | ✅ | ? | ❌ | ? | ? |
| Listen together / social | ◐¹² | ? | ? | ? | ? | ❌¹⁶ | ? | ✅¹⁷ |
| OS media controls / media keys | ✅ | ? | ✅ | ❌ | ? | ❌ | ✅ | ? |
| Interface languages | 15 | many | many | many | ? | ? | ? | many |

1. Runs in any browser; the official desktop and mobile apps wrap it.
2. Builds from the same code, but only Android and Windows are tested regularly.
3. Downloads songs, albums and playlists; a full offline mode is planned.
4. With the mpv backend (desktop builds).
5. Through a third-party server plugin.
6. Loudness normalization (ReplayGain is not named).
7. Lyrics are supported; synced lyrics are not documented.
8. "Play On" remote control from other Jellyfin clients.
9. DLNA/UPnP only.
10. Google Cast described as early stage.
11. Artist radio plus internet radio stations.
12. Needs the optional Pudim extras server (Last.fm; weekly discovery, release radar, daylist, Blend, "If you like X"; chat, Jam, collaborative playlists).
13. Through the Jellyfin server's Last.fm plugin, not the client.
14. Through the AudioMuse integration.
15. The smart playlist editor is Navidrome-only.
16. On the roadmap.
17. SyncPlay, built into the Jellyfin server.
18. Same folders as Android Auto. A real car needs Apple's CarPlay audio entitlement (see Building).
19. Google Cast from every platform (phone and desktop): the queue stays in the app and each track streams from Jellyfin straight to the Chromecast. Not tried on a real Chromecast yet.
20. Android and Windows download and install new builds from the extras server. Other platforms: get the new build from [Releases](https://github.com/thiago-slb/pudim-music/releases).
21. Through the app stores.

As of November 2026. Other clients' features come from each project's README, website, store page or release notes:
[Finamp](https://github.com/finamp-app/finamp) ·
[Feishin](https://github.com/jeffvli/feishin) ·
[Symfonium](https://symfonium.app/) ·
[Manet](https://apps.apple.com/us/app/manet-music/id6470928235) ·
[Jellify](https://github.com/Jellify-Music/App) ·
[Supersonic](https://github.com/dweymouth/supersonic) ·
[Jellyfin Web](https://github.com/jellyfin/jellyfin-web).
Corrections are welcome: open an issue with a link.

## Getting started

Download a build from the [releases](../../releases) (or the latest CI artifact), open the app and type:

- **Jellyfin server**: your server address, e.g. `https://jellyfin.example.com`
- **On the local network** (optional): a LAN address, e.g. `http://192.168.0.10:8096`, used whenever it answers
- **Extras server** (optional): the address of a [pudim-server](https://github.com/thiago-slb/pudim-server), if you run one

Then sign in with your Jellyfin user name and password. The password goes only to your server; the app keeps
just the access token (Windows Credential Manager / Android Keystore).

## Building

Pushing a tag like `v1.0.0` runs the [Release workflow](.github/workflows/release.yml), which builds Android,
Windows, macOS and Linux and attaches them to the GitHub release (macOS builds are not signed: open with right
click > Open the first time).

Requirements: [Flutter](https://flutter.dev) 3.50 or newer.

```sh
flutter pub get
flutter run            # current platform
flutter test
```

- **Android**: `flutter build apk --release`. To sign with your own key, create `android/key.properties`
  (ignored by git) with `storeFile`, `storePassword`, `keyAlias` and `keyPassword`; without it the debug key is used.
  To use your own application id, set `PUDIM_APP_ID` (or `-Ppudim.appId=...`); the default is `io.github.thiagoslb.pudim`.
- **Windows**: `flutter build windows --release`. The media controls plugin needs [rustup](https://rustup.rs).
  `windows/installer.iss` builds an installer with [Inno Setup 6](https://jrsoftware.org/isinfo.php).
- **macOS / iOS / Linux / web**: the standard `flutter build <platform>`. These targets compile but get less testing.
- **CarPlay** (`ios/Runner/CarPlaySceneDelegate.swift`): simulator builds already include the CarPlay entitlement,
  so it shows up in Xcode's CarPlay simulator (I/O → External Displays → CarPlay). For a real car, ask Apple for the
  [CarPlay audio entitlement](https://developer.apple.com/carplay/), add it to your provisioning profile and set
  `CODE_SIGN_ENTITLEMENTS = Runner/CarPlay.entitlements` for device builds. Open the app on the iPhone once before
  connecting: the car lists come from the Flutter side.

### Default addresses for your own builds

The source code ships with no server addresses. To prefill the login screen in your own builds, copy
`pudim.example.json` to `pudim.local.json` (ignored by git), fill it in and build with:

```sh
flutter build apk --release --dart-define-from-file=pudim.local.json
```

| Key | Meaning |
|---|---|
| `PUDIM_SERVER_URL` | Main Jellyfin address |
| `PUDIM_SERVER_LAN_URL` | Optional LAN address, tried first |
| `PUDIM_EXTRAS_URL` | Optional extras server |
| `PUDIM_LEGACY_DATA_DIR` | Windows only: old data folder under `%APPDATA%` to copy on first launch, if an earlier build of yours used another CompanyName/ProductName |

Everything can also be changed in the app (login screen and Settings).

## Updates, changelog and lessons

How the in-app updater works and what a release must keep (same application id and signing key):
[docs/updates.md](docs/updates.md). Changes per build: [CHANGELOG.md](CHANGELOG.md). Bugs that reached
real devices and the guards against them: [docs/lessons.md](docs/lessons.md).

## Translations

Texts live in [`lib/l10n/`](lib/l10n) as ARB files and are compiled with Flutter's
[gen-l10n](https://docs.flutter.dev/ui/accessibility-and-internationalization/internationalization):
`app_pt.arb` is the template (and the fallback); every other `app_<code>.arb` is a translation. Fixes from native
speakers are very welcome.

To add a language:

1. Copy `lib/l10n/app_en.arb` to `lib/l10n/app_<code>.arb` (e.g. `app_fr.arb`), set `"@@locale"` to the code and
   translate the values. Keep the `{placeholders}` and the ICU `plural`/`select` structure; the `@key` entries in
   `app_pt.arb` describe the placeholders.
2. Add the code to `appLanguages` and its native name to `appLanguageNames` in
   [`lib/l10n/l10n.dart`](lib/l10n/l10n.dart).
3. Run `flutter gen-l10n` (or just `flutter run`), then `flutter analyze` and `flutter test`.

Names of the auto-generated playlists (e.g. "Descobertas", "Mistura da semana", "Radar de Novidades") are matched by
the extras server and stay as they are in every language.

## Privacy

Pudim talks only to the servers you configure: your Jellyfin server and, if set, your extras server.
There is no analytics or telemetry. Diagnostics stay on the device unless you share them yourself. The optional
live mode of the visualizer on Android asks for the microphone permission: it only reads the levels of Pudim's own
playback and records nothing. On Android, plain HTTP is allowed because home servers often use it on the
local network; prefer HTTPS for remote access.

## Contributing

Issues and pull requests are welcome. Please run `flutter analyze` and `flutter test` before opening a PR.

## License

[GPL-3.0](LICENSE). Pudim is not affiliated with the Jellyfin project.
