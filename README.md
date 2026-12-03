# Soranix

A native iPhone music player for your own audio files, with the look of the [Soranix](https://github.com/mixooo/Soranix) desktop player (a classic Winamp-style skin). No streaming and no web views: it plays files stored on the phone.

Unofficial. Not made by or affiliated with the Soranix project; the name, skin colors and icon come from it.

## Features

- **Add music without copying**: **+ ADD → Songs** or **Folder** links to your files where they are (iCloud Drive included) and plays them from there. Nothing is copied. Songs in a linked folder that aren't downloaded yet are added instantly by file name; each one downloads and gets its real title, artist, art and length the first time it plays (Apple's picker downloads iCloud songs before handing them over, so Folder is the fast way). Linked folders are rescanned when the app opens or when you pull down on the library, so songs you add to the folder show up on their own. **FOLDERS** (under the library) lists linked folders; swipe one to unlink it. Supports MP3, M4A/AAC, ALAC, FLAC, WAV, AIFF and CAF.
- **Folders become playlists**: every linked folder that holds songs becomes a playlist with the folder's name, in file order (pick Flacbox's Music folder to get each of its playlist folders). Your own reordering is kept; new songs are added at the end.
- Songs copied in by older versions switch over to the original when their folder is linked (same name and size), and Soranix deletes its copy. Files dropped into **On My iPhone > Soranix** still work too.
- **Library**: songs, albums and artists, with search. Tags and cover art are read from the files; untagged "Artist - Title.mp3" names are split automatically.
- **Playlist window** (the queue): tap to jump, EDIT to reorder or delete, SAVE to make it a playlist.
- **M3U/M3U8 playlists** (e.g. exported from Flacbox): pick them in **+ ADD → Songs** or open them from Files. Soranix makes a playlist with the same name from songs already in your library, matching by file name, then artist and title, and tells you how many it found. Importing the same playlist again updates it. Flacbox's own `.lsbackup` files are encrypted and can't be read.
- **Playlists**: create, rename, reorder, delete. Long-press any song, album or artist for Play Next, Add to Queue, Add to Playlist and Remove. Swipe a song left to Remove or Queue it. Removing never touches your files in Files.
- **Player**: LCD time (tap for time remaining), scrolling title, bitrate/sample rate, seek and volume, shuffle and repeat (off / all / one).
- **10-band equalizer** with preamp and presets. It runs inside the audio engine, so it also works in the background. Double-tap a slider to zero it.
- **Visualizer**: spectrum or oscilloscope in the player (tap it to switch or turn it off) and full size in the VIS tab with cover art. Paused while the app is in the background.
- **Background playback** with lock-screen, Control Center and headphone controls. Pauses when headphones are unplugged.
- The queue, position, EQ and settings are kept between launches.

## Build

Every push to `main` builds an unsigned IPA on GitHub Actions and publishes it as the `latest` release. Sign it yourself (e.g. with Signulous).

Built with [xtool](https://xtool.sh) (SwiftPM, no Xcode project). Source is in `Sources/Soranix/`.
