# Linux release build and offline GUI smoke

Revision `69b311d16be0ea74869defaf2d142e73f33001aa`, based on `38324c0365d91e95a34786177eb812a2d04e0c1a`. The Fedora x86_64 checkout used an absolute `.local/flutter` symlink pointing outside the worktree, Flutter 3.50.0, Rust 1.94.1 and the Ubuntu 24.04 image built from `tests/linux-builder.Dockerfile`.

The previous script failed to launch its Flutter executable with `no such file or directory` in this checkout. Only the checkout was mounted. A separate preflight also found that its hard-coded Compose network was initially absent. The new builder resolves and mounts the SDK and package cache, uses ordinary Docker build networking and preserves the default debug output for `make client`.

`PUB_CACHE="$HOME/.pub-cache" scripts/build-linux.sh --release` exited 0 with a fresh Linux CMake and Cargo output directory. The local Cargo source cache had been primed with the locked dependencies. Flutter resolved the locked pubspec from cache. CMake invoked the repository's `src/key_directory/Cargo.toml` release build. `cmp` verified that the bundled FFI library and its Cargo output were byte-identical. `nm -D` showed the Flutter Rust Bridge native-client symbols and all three `securemesh_kt_*_v1` entry points. `shellcheck` and `bash -n` passed for the script.

| Packaged file under `apps/client_flutter/build/linux/x64/release/bundle` | SHA-256 |
|---|---|
| `securemesh_client` | `1da013f65e85435d23dd7b791dc8c8c1487c8d8536c11c05ff29be22020147a5` |
| `lib/libapp.so` | `195bc2102c371fec62a2c204619dafddfe39255a53e6fa48cbb1b4996c834e5b` |
| `lib/libsecuremesh_crypto.so` | `58590338d7b4f2aa862e2337ad1fa7b05b00f82b327264bb7a590b042ab9564e` |

`tests/gui/linux_screen_lock.py` passed with a disposable profile, Xvfb, an isolated D-Bus session and `docker run --network none`. The test unlocked the real packaged client, found the fixture identity in settings, verified that unrelated/malformed events did not lock it, delivered an authentic screen-lock event, then reopened the encrypted profile manually. The fixture CLI was built separately from the same source (`948604aebfbdb8e85d4ee8dc4c42761c64b27569a40587445cdc57ad66293f23`). The app loaded the library from its bundle. No production service or system package installation was involved.

The GUI smoke used the prepared test image `securemesh-linux-builder:proof-69b8142` (image ID `e9dc5c88063b5b88d300c48c25a12f66ef56d3688131afd7bace09d5ee4ac6d6`) for OCR and X11 automation. The WebRTC plugin reported that optional Linux system-audio loopback capture is disabled in this builder. Microphone and call quality, accessibility, hardware, and other operating systems were outside this test.

The compatibility invocation `PUB_CACHE="$HOME/.pub-cache" scripts/build-linux.sh` also exited 0 and produced the executable at `apps/client_flutter/build/linux/x64/debug/bundle/securemesh_client`.
