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

## Offline stream selection

The default build still uses Foundation. On Apple silicon with Blood 0.0.22,
run `BUSIC_BLOOD=1 ./build.sh` to link the same selector tested on Linux.
Both paths prefer audio 234 to 233 and fall back to the master playlist.
No media or account is needed for the parser checks.

On Linux x86-64, compare the Blood C entry point with Python's compiled
byte regexes on synthetic playlist text. These are parser timings only.
They include the Python call into Blood and do not measure Foundation,
network requests, playback or the size of a linked Mac app.

```sh
blood test
blood build busic --release --opt z --emit cdylib -o /tmp/busic.so
uv run --no-project python - <<'PY'
import ctypes, re, timeit, statistics
lib = ctypes.CDLL('/tmp/busic.so')
pick = lib.busic_audio
pick.argtypes = ctypes.c_char_p, ctypes.c_size_t
pick.restype = ctypes.c_uint64
high, low = [re.compile(rb'https://[^"\r\n]+/itag/' + kind + rb'/[^"\r\n]+') for kind in (b'234', b'233')]
for audio in (b'234', b'233', b'140'):
    data = b'https://example.invalid/itag/137/video\n' * 128 + b'URI="https://example.invalid/itag/' + audio + b'/audio"\n'
    found = high.search(data) or low.search(data)
    assert pick(data, len(data)) == ((found.start() << 32) | found.end() if found else 0)
    for name, expr in [('Blood', 'pick(data, len(data))'), ('re', 'high.search(data) or low.search(data)')]:
        times = timeit.repeat(expr, globals=globals(), number=1000, repeat=7)
        print(audio, name, round(statistics.median(times) * 1000, 2), 'us')
PY
```
