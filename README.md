# mpv-fzf-playlistf

[![Lint](https://github.com/khonsaloh/mpv-fzf-playlist/actions/workflows/lint.yml/badge.svg)](https://github.com/khonsaloh/mpv-fzf-playlist/actions/workflows/lint.yml)

Ultra-fast, zero-dependency `fzf`-style fuzzy playlist manager for **mpv** (Desktop, Termux, and mpv-android).

## Highlights

- **Universal compatibility:** Uses pure `any_unicode` forced keybindings and script messages (no `mp.input` dependency), working identically on Desktop Linux/Windows, Termux, and `mpv-android`.
- **O(1) pre-baked ASS rendering:** Formats lines once on load and joins visible rows via `table.concat`.
- **Atomic `memory://` M3U loading:** Directory scans (`Ctrl+L`), natural alphanumeric sorting (`Ctrl+O`), reversing (`Ctrl+R`), and shuffling (`Ctrl+S`) happen in a single atomic `loadlist` call.
- **Save & Load `.m3u` playlists:** Interactive save (`Ctrl+G`) and fuzzy M3U loader (`Ctrl+Y`).
- **Async `yt-dlp` title resolution:** Fetches titles for HTTP/HTTPS URLs in the background without blocking playback.
- **OSC / Toolbar compatible:** Responds to `script-message-to fzf_playlist toggle` and standard `playlistmanager` messages.

## Installation

```sh
git clone https://github.com/khonsaloh/mpv-fzf-playlist.git
cd mpv-fzf-playlist
./install.sh
```

## Keybindings (when open)

| Key | Action |
| :--- | :--- |
| `Shift+Enter` | Toggle playlist browser |
| Type text | Fuzzy filter (`fzf` word + subsequence match) |
| `Up` / `Down` / `Ctrl+P` / `Ctrl+N` | Move cursor |
| `Enter` | Play selected item |
| `Alt+Up` / `Alt+Down` | Move item up/down in playlist |
| `Del` | Remove item from playlist |
| `Ctrl+L` | Load all media files in current directory |
| `Ctrl+O` / `Ctrl+R` / `Ctrl+S` | Sort (natural) / Reverse / Shuffle |
| `Ctrl+G` / `Ctrl+Y` | Save `.m3u` / Load saved `.m3u` |
| `Esc` / `Ctrl+C` | Close |
