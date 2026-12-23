<picture>
  <source media="(prefers-color-scheme: dark)" srcset="logo/wordmark-dark.svg">
  <img src="logo/wordmark-light.svg" alt="busic" height="56">
</picture>

A YouTube Music player that lives in the menu bar of your Mac. Click the drop, search, play.

<img src="docs/busic.png" alt="busic playing a playlist" width="300">

- One 110 KB program, no web page inside. It needs macOS 14 and nothing else.
- Picking a song starts a radio of songs like it. Return plays the first result.
- Shuffle, loop and its own volume.
- Media keys work. Music goes on while the window is closed.
- The list button opens your playlists and liked music, with the mixes, albums and new releases YouTube Music picks for you below them. The first time, your browser opens and asks if YouTube on TV may use your account: that is busic. It never sees your password. Sign out also takes the permission back.
- Right-click the drop to open it at login, sign out or quit.

It isn't in the Dock or in the app switcher. You don't need an account to search and play. It speaks YouTube's unofficial API, which can change at any time.

## In numbers

| | |
|---|---|
| Size of the app | 110 KB |
| Download | 36 KB. The [YouTube Music desktop app](https://github.com/pear-devs/pear-desktop) is 121 MB |
| Memory while playing | 49 MB |
| Processor while playing | 1% of one core |

Measured on an Apple silicon Mac.

## Build

```sh
./build.sh    # needs Apple's command line tools
cp -R busic.app /Applications
```

## License

[MIT](LICENSE)
