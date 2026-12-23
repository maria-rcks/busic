# busic

A YouTube Music player that lives in the menu bar of your Mac. Click the drop, search, play.

- One 90 KB program, no web page inside. It needs macOS 14 and nothing else.
- Picking a song starts a radio of songs like it. Return plays the first result.
- Media keys work. Music goes on while the window is closed.
- Right-click the drop to open it at login or to quit.

It isn't in the Dock or in the app switcher. It doesn't sign in, so your own playlists aren't there. It speaks YouTube's unofficial API, which can change at any time.

## Build

```sh
./build.sh    # needs Apple's command line tools
cp -R busic.app /Applications
```
