# Soranix

A native iPhone music player for your own audio files, with the look of the [Soranix](https://github.com/mixooo/Soranix) desktop player (a classic Winamp-style skin). No streaming and no web views: it plays files stored on the phone.

Unofficial. Not made by or affiliated with the Soranix project; the name, skin colors and icon come from it.

## Features

- **Music folder, Flacbox style**: **+ ADD → Link Music Folder** links a folder once (go into the folder and wait for **Open**; iOS checks a big iCloud folder first, so a smaller folder like a playlist folder is quicker), e.g. iCloud Drive → Flacbox → Music. Songs play from there; nothing is copied. To add songs, save them into that folder with the Files app or **Share → Save to Files**; Soranix picks them up when it opens or when you pull down on the library. Songs not downloaded yet show up instantly by file name and download (with their real title, artist, art and length) the first time they play. **FOLDERS** (under the library) lists linked folders; swipe one to unlink it. Supports MP3, M4A/AAC, ALAC, FLAC, WAV, AIFF and CAF.
- **Add Songs, Flacbox style**: **+ ADD → Add Songs** (or the eject button, or **+ SONGS** in a playlist) opens an in-app browser: your linked folders, **Files in this application** (On My iPhone > Soranix) and, in a playlist, the **Library**. Open folders, tick songs (**Select all**, **Search**), then ✓. Songs play from where they are; nothing is copied, and Apple's Files picker isn't used. iCloud songs show up at once and download when they first play.
- **Folders become playlists**: every linked folder that holds songs becomes a playlist with the folder's name, in file order (pick Flacbox's Music folder to get each of its playlist folders). Your own reordering is kept; new songs are added at the end.
- Songs copied in by older versions switch over to the original when their folder is linked (same name and size), and Soranix deletes its copy. Files dropped into **On My iPhone > Soranix** still work too.
- **Library**: songs, albums and artists, with search. Tags and cover art are read from the files; untagged "Artist - Title.mp3" names are split automatically.
- **Playlist window** (the queue): tap to jump, EDIT to reorder or delete, SAVE to make it a playlist.
- **M3U/M3U8 playlists** (e.g. exported from Flacbox): pick them in **+ ADD → Playlist File** or open them from Files. Soranix makes a playlist with the same name from songs already in your library, matching by file name, then artist and title, and tells you how many it found. Importing the same playlist again updates it. Flacbox's own `.lsbackup` files are encrypted and can't be read.
- **Playlists**: create, rename, reorder, delete. Long-press any song, album or artist for Play Next, Add to Queue, Add to Playlist and Remove. Swipe a song left to Remove or Queue it. Removing never touches your files in Files.
- **Player**: LCD time (tap for time remaining), scrolling title, bitrate/sample rate, seek and volume, shuffle and repeat (off / all / one).
- **10-band equalizer** with preamp and presets. It runs inside the audio engine, so it also works in the background. Double-tap a slider to zero it.
- **Visualizer**: spectrum or oscilloscope in the player (tap it to switch or turn it off) and full size in the VIS tab with cover art. Paused while the app is in the background.
- **Background playback** with lock-screen, Control Center and headphone controls. Pauses when headphones are unplugged.
- The queue, position, EQ and settings are kept between launches.
- **Plug-ins** (puzzle-piece button next to the tabs), each off by default, modeled on [MacAmp](https://github.com/alexrel/macamp)'s:
  - **Lyrics**: from the file's tags, a `.lrc` file next to the song, or [LRCLIB](https://lrclib.net). Shown in **VIS ▸ LYRICS**; synced lines are highlighted and a tap jumps there.
  - **Sleep Timer**: 15–120 minutes or end of track, then stop with fadeout, stop or pause. Off again after it fires or a restart.
  - **ReplayGain**: every song at the same loudness, from ReplayGain tags or an EBU R128 measurement (−18 LUFS), never past the song's peak. Files aren't changed.
  - **Last.fm Scrobbler**: half the song or 4 minutes, songs over 30 seconds, offline plays queued. Needs your own free API key from last.fm/api/account/create; the password is used once to sign in and isn't stored.

## Build

Every push to `main` builds an unsigned IPA on GitHub Actions and publishes it as the `latest` release. Sign it yourself (e.g. with Signulous).

Built with [xtool](https://xtool.sh) (SwiftPM, no Xcode project). Source is in `Sources/Soranix/`.
