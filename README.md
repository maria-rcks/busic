<picture>
  <source media="(prefers-color-scheme: dark)" srcset="logo/wordmark-dark.svg">
  <img src="logo/wordmark-light.svg" alt="busic" height="56">
</picture>

A YouTube Music player that lives in the menu bar of your Mac. Click the drop, search, play.

You don't need an account to search and play. It speaks YouTube's unofficial API, which can change at any time.

<img src="docs/busic.png" alt="busic's window under the menu bar" width="300">

## How much smaller

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/numbers-dark.svg">
  <img src="docs/numbers-light.svg" alt="Download: busic 36 KB, YouTube Music app 121 MB." width="760">
</picture>

While playing it uses 49 MB of memory and 1% of one core, on an Apple silicon Mac. [All numbers](docs/numbers.md)

## Build

```sh
./build.sh    # needs Apple's command line tools
cp -R busic.app /Applications
```

[In detail](docs/guide.md)

## License

[MIT](LICENSE)
