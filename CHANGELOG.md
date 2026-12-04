# Changelog

Build numbers are the `appBuild` in `lib/version.dart` (the Android `versionCode`). Builds are
published to the extras server and installed by the in-app updater; see [docs/updates.md](docs/updates.md).

## Build 40
- Home: tapping a card in "Recommended radios" opens the radio's page (its songs, the play button, shuffle and the
  usual menus) instead of starting it right away, like every other card. The play button on the card still plays
  it directly, and the page shows the same songs that play.

## Build 39
- Faster start: LAN and remote addresses are probed at the same time and the first one that answers is used; with no
  network the app opens offline right away. Home and Your Library open from the device's copy and refresh in the
  background; the page cache is capped at 50 MB.
- Queue: drag to reorder (also between "Next in queue" and "Next from"), swipe to remove with Undo, Clear and
  Clear queue with Undo, Save queue as playlist. No more 200-row limit; edits sync to your other devices.
- Long lists (Liked Songs, big playlists, albums) build only the rows on screen; covers are decoded at their size.
- Settings > Storage: space per downloaded album and playlist, remove with Undo, remove all, clear image and page
  caches, free space. Download quality: original or AAC 320/256/192/128 kbps, with re-download in the new quality.
- Settings > Sound: normalization Off/Track/Album/Auto with pre-amp and louder playback for quiet tracks; equalizer
  with 18 presets, custom curves, saved profiles, pre-amp, bass boost and surround (Android), with a link to the
  system's spatial audio settings on Android 13+. Equalizer and bass boost on Windows and Linux too. Fixed
  normalization on Windows and Linux, which was three times too strong.
- Lyrics on the visualizer screen take half of it and scroll; the effects follow the music (on-device analysis of
  loudness, bass and beats; optional live mode on Android, which asks for the microphone permission and records
  nothing).
- Login: finds Jellyfin servers on your network, completes partial addresses, and says what went wrong (wrong
  password, certificate, timeout, not a Jellyfin server, ...).
- Diagnostics: errors are kept in a local log; Settings > About can share or copy it with addresses, names and
  tokens removed.
- Accessibility: TalkBack/VoiceOver labels, states and actions (tabs, toggles, seek bars, mini player, track rows,
  queue move/remove), layouts that grow with large text, AA contrast in every theme, 48 dp tap targets, and the
  Android widget translated into all 15 languages.

## Build 38
- Android: fixed the release app closing right after opening (builds 36 and 37). R8 removed a constructor that
  WorkManager, used by background downloads, creates by reflection; the release build now keeps those classes.

## Build 37
- "If you like X" and "X radio": every day the extras server picks three artists you play a lot and builds two
  playlists for each from similar artists in your library (Deezer's related artists, their related artists and
  AudioMuse's sound-alike artists, combined). They get their own covers, show up on Home ("If you like…"), in
  Made for you, in the car, and keep your edits while the artist stays the same.
- Home: "Because you listen to X" rows with similar artists, the ones in your library first, then a few to discover
  (they open the catalog page, where you can ask for a download; nothing downloads on its own).
- Artist page: "Fans also like" uses the same similar artists (library first) and adds "Discover similar artists".
  Album page: "Fans also like" for the album's artist.
- Voice: "artists like X", "if you like X", "artistas parecidos com X", "se você gosta de X" and "something like X"
  play X's radio from the extras server when there is one.

## Build 36
- Downloads to the device no longer get stuck: they had no timeouts (a stalled connection held
  the queue forever), and downloads left from last time did not resume when the app opened.
- Android: downloads run in the background for real. They keep going with the app closed and
  the screen off, resume after a reboot or when the network is back, and show a notification
  with progress, Pause / Resume and Cancel. New setting: download on Wi-Fi only (on by default).
  Low storage and sign-in problems show a notice with Retry.

## Build 35
- Android Auto and voice. "Ok Google, play … on Pudim" (in the car, or Google Assistant on the
  phone) now plays artists, albums, playlists and genres, not only song titles, and understands
  requests like "my liked songs", "new music", "my mix", "something like X", "shuffle X", "my
  playlist X", "the 90s" and moods ("relaxing music"), in English and Portuguese. Google's
  artist / album / song / playlist / genre hints are used when it sends them.
- The car has four tabs (Home, Made for you, Playlists, Library), Shuffle and Radio rows on
  artists, albums, playlists and genres, search results grouped by type, and a message when
  you are signed out, the server does not answer or nothing matched.

## Build 34
- Stays signed in when Android Auto starts the app in the background. The token's native
  channel only existed once the app's screen opened; started by the car, the app could not read
  the token, came up signed out, and the next time it was opened showed the sign-in screen.

## Build 33
- Home: the All / Music / Podcasts chips scroll sideways, so the chat and downloads icons on the
  right always fit on narrow phones.

## Build 32
- Google Play build (`--dart-define=PUDIM_STORE=play`): the in-app updater is off.

## Build 31
- Glass theme: the little bars under the cover became a visualization panel (Waves, Swirl, Bars,
  Nebula, original drawings in the theme's colors; decorative, not driven by the audio). A tap
  opens it full screen: close, switch (button, swipe or arrow keys), previous / play / next, and
  the lyrics pass by in a band at the bottom (synced line by line, plain lyrics scroll with the
  track). Esc closes; the choice is remembered.
- Chat and Jam invites: the app checks for new messages from launch (not only after the chat
  icon showed up) and right when it comes back to the foreground, so the invite notification
  shows up sooner. With the app closed there is still no push (the panel has no channel to the
  phone yet).

## Build 30
- The player is back in the notification shade, on the lock screen and in the car's controls.
  Since build 27 the release build's resource shrinker removed the like / shuffle / repeat
  button icons (the media session names them only as strings), audio_service then failed to
  build the playback state (a car button needs an icon), and the notification vanished.
  `res/raw/keep.xml` keeps them, and a test checks every icon the media session names is kept.

## Build 29
- Queue review (new end-to-end queue tests: the real player on a fake audio engine, 33 scenarios):
  - Going back and forward again kept the songs added with "Add to queue" only as plain
    playlist tracks: "Add to queue" then went before them. Queued songs now stay queued.
  - Playing a list with no page of its own (search results, a mix) after a playlist kept the
    old playlist as the queue's origin (Smart Shuffle and the "playing from" link pointed at it).
  - After reopening the app, "previous" went to the track before instead of restarting the one
    it was in the middle of.
  - Shuffle order: the original order is saved too, so turning shuffle off after a restart
    brings the playlist order back.
  - Tapping a song on disc 1 of a multi-disc album queued only that disc; it now queues the
    whole album from that song.
  - Tapping an earlier song in the queue (also from the car) no longer leaves later songs
    marked as queued.
  - The car / notification shuffle button is a plain on/off (in a playlist it took two taps to
    turn off, through Smart Shuffle).
  - Smart Shuffle, the gapless advance and a failed load no longer touch a player that was
    already closed.

## Build 28
- Android Auto: when the car starts the app, the mini player now shows the track and cover. The
  player came up before the login loaded, building the track info failed silently and nothing
  sent it again; now the title goes right away, the cover follows once the login loads, and any
  missing or stale track is re-sent on the next player change.
- Every playlist is editable, including Spotify/Deezer imports and the ones the panel builds
  (Descobertas da semana, Mistura da semana, Radar de Novidades, daylist, Blend): they show in
  "Add to playlist", and tracks can be removed, reordered and shared for editing. The panel's
  refresh keeps tracks added by hand and does not bring back removed ones.
- Radar de Novidades "Refresh" gives feedback: the button spins ("Looking for new releases…")
  while the panel works, which can take a minute or more, and a message then says how many songs
  it has, which new releases started downloading, and the panel's note or error. The playlist
  reloads afterwards.
- Jam sync: a guest stopped following the host's track changes until the song ended, and a
  guest's play command could freeze the host the same way. just_audio's `play()` only completes
  when playback stops, and the Jam sync awaited it; it now starts playback without waiting, and
  each sync step is capped at 15 s so nothing can hold the Jam back again.

## Build 27
- Android Auto review:
  - Covers in the car folders: the car only loads content:// images, so server covers go through
    a small `CarArtProvider` (downloads once, cached, only from the app's own server).
  - The car shows the queue ("Up next", a window of 100 around the current track) and jumps to
    the tapped one.
  - Like, shuffle and repeat buttons in the car (and the expanded notification), showing the
    current state; shuffle/repeat also work from the assistant.
  - Search in the car (typed or spoken), playing the results from the chosen song.
  - Without a connection the car still lists Downloaded songs and plays them.
  - Downloaded songs show the cover saved with the download in the car, notification and lock
    screen (the server may not have it under that id anymore; the app already used the saved one).
  `test/media_session_test.dart`.
## Build 26
- Glass: filter pills, recent-search pills and the library sort button are glossy capsules like
  the play orb (`glassPill`); selected ones glow in the accent, the rest use a deep tint of it.
  They were flat dark capsules before.

## Build 25
- Back puts each page where you left it: the app navigates with `go`, which rebuilds pages, so
  `ScrollMemory` (wrapped around every shell page in the router) records the main list's offset
  per location and restores it once the list is long enough again (gives up after 4 s, or as soon
  as you scroll). New visits still start at the top. `test/scroll_memory_test.dart`.
## Build 24
- "Find lyrics" button where the lyrics card goes (Now Playing, right panel and the lyrics page)
  when a song has none. It asks the server's own lyrics providers first (saved next to the file,
  so every device gets them); if the server has none, it looks the song up in the public LRCLIB
  library (closest length, synced first), sends the .lrc to the server when the account may edit
  lyrics, and always keeps a copy on the device.

## Build 23
- Went through every section in every theme (`test/sections_looks_test.dart` opens all 17 phone
  sections with a fake server, checks for layout errors and can save a screenshot of each).
  Fixed what it found:
  - The library filter pills were centered; sideways pill rows now start at the left.
  - History: the back arrow sat on top of the title.
  - Search, Profile, Chats and Concerts titles (and the Profile section heading) now use the
    theme's page title instead of plain bold text.
  - Lyrics with nothing playing shows the themed empty state.
  - Wave: the selected bottom tab was 6 px taller than the bar (clipped with large fonts); the
    tabs now shrink to fit.

## Build 22
- Your Library follows the theme like the other pages: the theme's gradient behind the header,
  the title in the theme's page-title style (LCD text in Retrô, glow in Glass), the filter pills in
  the shared `PillBar` (one sideways line that grows with large fonts instead of a fixed 48 px row)
  and the sort button framed per theme. `test/library_looks_test.dart` renders the header in every
  theme and checks the pills share a line.

## Build 21
- Retrô theme: the phone tabs are back at the bottom as a row of raised bevel keys (the open one
  pressed in). The thin strip at the top read as a title bar, so the navigation looked gone. A
  test checks that every theme shows every tab and that the tabs react to taps.
- Recap shows only the current year, without year pills. Settings > History has the recaps of
  every year and of each month (pills that wrap on narrow screens) and the full list of plays,
  imported history included, loading 100 at a time. Needs the server's `/api/player/history`
  and `month` on `/api/player/recap`.
- Pills: every group (Shows upcoming/past, History years and months, recent searches, artist and
  search filters, library filters, Home tabs) goes through one `PillBar`, and each pill is only as
  wide as its label. A pill inside a wrapping group took the whole line, so they stacked one under
  the other. Pills also grow with large system fonts. `test/pills_test.dart` checks one line at
  360 dp in every theme, at normal and large font.

## Build 20
- Themes reach the inner pages: album, playlist and artist headers, search field and results
  chips, library list, queue, lyrics, recap, settings, dialogs, menus, bottom sheets, toasts,
  loading and empty states each follow the theme's own style (see [docs/themes.md](docs/themes.md)).
  Pages no longer hard-code dialog, sheet or button shapes.

## Build 19
- Resume on another device: every app sends its queue, position, context, shuffle and repeat to the
  extras server on each track change, on pause and every ~15 s while playing. Opening the app (or
  coming back to it) with nothing playing picks up what another device played last, paused at the
  same point; play continues from there, including from Android Auto. A queue playing here, a Jam
  or a Chromecast is never replaced. Needs the server's `/api/player/state`.

## Build 18
- Themes change the layout, not only the colors: each one has its own mini player, navigation,
  Now Playing, list density, play button and progress bar (see [docs/themes.md](docs/themes.md)).
  Renamed Noite, Rubi, Onda, Retrô and Vidro, with a miniature preview and descriptions that name
  no other product.

## Build 17
- Updates: Settings > About has "Check for updates", which runs the check and shows the result
  (up to date, downloading with progress, or the error). The strip above the mini player shows the
  download while it runs. Failures are logged (`updater:` in logcat / the console) instead of being
  swallowed; a check before sign-in retries in 30 s, and coming back to the app checks again after
  2 min. The app sends its build and platform so the server can log each check.

## Build 16
- Themes: Settings > Appearance offers five looks, switched instantly: Verde Noite (default),
  Vermelho, Roxo Onda, Retrô Amp (gray panels, green LCD title, level bars) and Clássico Azul
  (glossy black and blue). Only palettes and styling inspired by other players; no logos, icons or
  bundled fonts. See [docs/themes.md](docs/themes.md).

## Build 15
- Android: adaptive launcher icon (dark full background, cat inside the safe zone, monochrome layer),
  so Android Auto and launchers no longer show the square art on a white plate.

## Build 14
- Fix a track playing twice at the end (seen in Android Auto): when the player moved on to the
  preloaded track without the queue following, "next" replayed it. The queue now catches up from the
  player's current index stream and again when a track ends.

## Build 13
- Updates: a dialog offers the update as soon as it is downloaded; the app also checks when it comes
  back to the foreground (at most every 10 min) and every hour. A downloaded but never installed build
  no longer blocks newer ones.

## Build 12
- Android Auto: the car display, notification and lock screen follow the track that is actually
  playing after a gapless advance; an advance that arrived while the next track was being prepared is
  retried instead of dropped.
- Android Auto: monochrome app icon (`ic_stat_pudim`) declared as
  `com.google.android.gms.car.notification.SmallIcon`; the media service carries the app icon and label.

## Build 11
- Fix gray screens in every language but English (wrong Material localizations delegate).
- Windows: `PUDIM_LEGACY_DATA_DIR` copies login, settings, queue and downloads from an older data folder.

## Build 10
- Fix gray screen on Android at startup (media session attached while the player was still building).

## Build 9
- Chromecast, several accounts and servers, CarPlay, 12 more interface languages.

## Build 8
- First build from this repository; English and Spanish.

See [docs/lessons.md](docs/lessons.md) for the causes of the bigger bugs and the guards against them.
