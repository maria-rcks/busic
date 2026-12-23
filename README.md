# busic

A YouTube Music player that lives in the menu bar of your Mac. Click the drop, search, play.

- One 110 KB program that needs macOS 14 and nothing else. The only web page in it is Google's sign-in.
- Picking a song starts a radio of songs like it. Return plays the first result.
- Media keys work. Music goes on while the window is closed.
- The list button opens your playlists and liked music. The first time, it asks you to sign in on Google's own page. busic keeps the cookies from that and never sees your password.
- Right-click the drop to open it at login, sign out or quit.

It isn't in the Dock or in the app switcher. You don't need an account to search and play. It speaks YouTube's unofficial API, which can change at any time.

## Build

```sh
./build.sh    # needs Apple's command line tools
cp -R busic.app /Applications
```
