# Stillroom

Generate images, change clothes and change poses on your own Mac. Stillroom is a
native macOS app that runs open image models locally, with a bundled
[stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp) engine on
the GPU. No account, no telemetry, no update checks. Your photos never leave the
Mac.

![The start screen of the Image section](docs/images/create.png)

*The pictures in these screenshots are drawn placeholders, not generated images.*

## What it does

The **Image** section has four modes:

- **Create** an image from a description.
- **Clothes:** change an outfit, from an outfit photo, a description, or both.
- **Pose:** change a pose, from a pose photo or a preset.
- **Edit** with up to three photos and a brush. Pixels you did not paint stay exactly the same.

![Clothes, with the before and after slider](docs/images/clothes.png)

Add photos by dropping them, choosing a file, or pasting: each photo slot has a
**Paste** button, and Command-V fills the next empty slot. Results can be saved as
transparent cutouts, with an alpha channel.

**Audio** is planned. The app shows it as "coming soon", and nothing in it works yet.

- **History** with prompt, seed and settings, and one click to run an image again.

## Requirements

- A Mac with Apple Silicon and macOS 14 or later. Intel Macs are not supported.
- Free disk space for a model: 13 GB for Qwen Image 2.1 Turbo, 7.5 GB for FLUX.2 klein. That includes 2 GB of headroom.

| Memory | What to expect |
|---|---|
| 16 GB | The target of this app. Low Memory Mode is on by default and loads each part of the model only when it is needed. Close other large apps, and stay at or below 1280 pixels per side. |
| 24 GB or more | Low Memory Mode is off by default, so the model stays loaded between images. Larger sizes are possible. |

Speed and peak memory have not been measured yet for this release. If you
measure them, please open an issue with your Mac model, image size and time.

After a start or an idle unload, the engine needs 10 seconds or more to prepare the GPU.

## Install

### Download the app

1. Get `Stillroom-<version>.dmg` and its `.sha256` file from [Releases](../../releases/latest).
2. Check the download. In the folder that contains both files:

   ```bash
   shasum -a 256 --check Stillroom-*.dmg.sha256
   ```

3. Open the DMG and drag Stillroom to Applications.
4. The app is open source but not notarized by Apple, so macOS blocks it at first. After you have checked the download, remove the block:

   ```bash
   xattr -cr /Applications/Stillroom.app
   ```

   This turns off Apple's check for this one app. If you would rather not do that, build it yourself.

### Build it yourself

You need Xcode 26 or later and CMake (`brew install cmake`). In a clone of this repository:

```bash
scripts/build-engine.sh
scripts/build-app.sh
```

The first command compiles the engine from a pinned commit, which takes about five
minutes. The app is then at `build/app.noindex/Stillroom.app`; move it to Applications.

## Add a model

Stillroom contains no model weights. Open **Models**, then choose one of two ways.

![The Models section](docs/images/models.png)

### Download in the app

Accept the license if there is one, and choose **Download**. The app asks before it
turns off Offline Lock, and turns it on again when the download ends. Downloads can
be paused, continue where they stopped, and are checked against a SHA-256 hash
before they are used.

### Import without going online

1. On any computer, download the files of one model from the table below.
2. Move them to your Mac, for example on a USB drive. Keep the file names.
3. Drop them on **Import without internet** in **Models**.

Offline Lock stays on the whole time. Leave **Verify checksums** on to be sure
the files are complete and unchanged.

**Qwen Image 2.1 Turbo (4-bit)**, 11.1 GB in total. License: Qwen Research License (Non-Commercial).

| Folder | File | Size | SHA-256 |
|---|---|---|---|
| `diffusion_models` | [Qwen-Image-2.1-Turbo-AD-Q4_K.gguf](https://huggingface.co/AtomicChat/Qwen-Image-2.1-Turbo-GGUF/resolve/cbcb9ff83b17e1eeef693479a8d34cea355a0ee4/Qwen-Image-2.1-Turbo-AD-Q4_K.gguf) | 4.20 GB | `4bb73c53cbe284bbd6d69b9fdc59539c531f0389dd2aa567663d777f8130bc59` |
| `text_encoders` | [Qwen3VL-8B-Instruct-Q4_K_M.gguf](https://huggingface.co/Qwen/Qwen3-VL-8B-Instruct-GGUF/resolve/f982a07559d4a2f6c8744d840bf6fccab30eea96/Qwen3VL-8B-Instruct-Q4_K_M.gguf) | 5.03 GB | `67d1659bfe71b89d50b45a4ad1a9e5b997e5bb16ce5da66a6a6167abd569e9e2` |
| `text_encoders` | [mmproj-Qwen3VL-8B-Instruct-F16.gguf](https://huggingface.co/Qwen/Qwen3-VL-8B-Instruct-GGUF/resolve/f982a07559d4a2f6c8744d840bf6fccab30eea96/mmproj-Qwen3VL-8B-Instruct-F16.gguf) | 1.16 GB | `ca524100ebf825c9a870db1c580d03879e0da0ab2541697e2458e64891cf9d38` |
| `vae` | [qwen_image_2.1_vae_bf16.safetensors](https://huggingface.co/Comfy-Org/Qwen-Image-2.1/resolve/aacf31a6d48e707f352ecba714cee0680da3479b/vae/qwen_image_2.1_vae_bf16.safetensors) | 676 MB | `bb21f7473051e1ac368515dd3f2e15cd44d7a11748ee8823e1ddca3e4876b7c9` |

**FLUX.2 [klein] 4B (4-bit)**, 5.3 GB in total. License: Apache License 2.0.

| Folder | File | Size | SHA-256 |
|---|---|---|---|
| `diffusion_models` | [flux-2-klein-4b-Q4_0.gguf](https://huggingface.co/leejet/FLUX.2-klein-4B-GGUF/resolve/3b1f5a9dc3abb32238b053aeb3d823c30afdacbd/flux-2-klein-4b-Q4_0.gguf) | 2.46 GB | `d1023499ef3f2f82ff7c50e6778495195c1b6cc34835741778868428111f9ff4` |
| `text_encoders` | [Qwen3-4B-Q4_K_M.gguf](https://huggingface.co/unsloth/Qwen3-4B-GGUF/resolve/22c9fc8a8c7700b76a1789366280a6a5a1ad1120/Qwen3-4B-Q4_K_M.gguf) | 2.50 GB | `f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a` |
| `vae` | [flux2-vae.safetensors](https://huggingface.co/Comfy-Org/Flux-2-Klein-4B/resolve/5b3abca5c0dc1ecd4eaf3340868d09063fc1c965/split_files/vae/flux2-vae.safetensors) | 336 MB | `868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3` |

Use the VAE listed with each model. The older Qwen-Image 1.0 VAE does not work with
Qwen Image 2.1.

## Security and offline isolation

| Boundary | How it works |
|---|---|
| **The app** | One class, `NetworkGate`, can open internet connections. It starts locked. Unlocked, it allows only HTTPS to `huggingface.co` and `hf.co` and their subdomains, and it checks every redirect. |
| **The engine** | Runs in a macOS sandbox that denies all outgoing connections. It can read the model files, system files and the app itself, and can write only to the app's temporary folder. It is compiled without TLS, which leaves out the model downloader that the upstream engine includes. |
| **Between them** | The engine listens on `127.0.0.1` only and needs a new random key each time it starts. The app checks the listening address before it sends anything. |
| **Your files** | Everything is in `~/Library/Application Support/Stillroom.noindex`. Spotlight skips that folder. Models and temporary files are left out of Time Machine; your images are not. Exported images contain no prompt, seed or file path unless you turn that on. |

### Check it yourself

**Airplane test.** Install a model, turn off Wi-Fi and unplug any network cable. Everything except model downloads keeps working.

**List open connections** while an image is being generated:

```bash
lsof -nP -i -a -c Stillroom -c sd-server
```

You should see only addresses that start with `127.0.0.1`.

**Watch traffic per process** for as long as you like (press `q` to stop):

```bash
nettop -p $(pgrep -x Stillroom)
```

**Check that the engine has no TLS or HTTP client library.** This prints `0`:

```bash
otool -L /Applications/Stillroom.app/Contents/Resources/bin/sd-server | grep -ciE 'ssl|curl|CFNetwork'
```

**Run the sandbox tests** in a clone of this repository. They try to reach the internet,
read private folders and write outside the temporary folder, and check that each attempt fails:

```bash
scripts/test-sandbox.sh
```

The app also keeps a log of every connection it allowed or blocked: choose **View > Show Privacy & Engine Logs**.

### Known limits

- The sandbox uses `sandbox-exec`, which Apple has marked as deprecated but which still works. If macOS removes it, the engine will not start. It never falls back to running without a sandbox.
- macOS lets a sandboxed program listen on all network interfaces on its allowed port. That is why the app checks the real listening address each time, and stops the engine if it is anything but `127.0.0.1`.
- **Read the license** opens a web page in your browser. The app itself does not load it.
- Developer settings can turn the engine sandbox off. It is on again at every launch, and turning it off is logged.

## Development

```bash
swift test
```

| Path | Contents |
|---|---|
| `Sources/StillroomCore` | Network gate, downloads, vault, engine process, API client |
| `Sources/Stillroom` | SwiftUI app |
| `App/Resources/models.json` | Model list: files, hashes, licenses, settings |
| `App/Resources/sandbox/sd-server.sb` | Engine sandbox profile |
| `scripts/` | Engine build, app build, DMG, icon, sandbox tests |

There are no third-party Swift packages, and a test fails if one is added or if any
other file starts to use the network.

**Colours:** each mode has its own colour, defined in `Sources/Stillroom/Views/Style.swift`. A test measures the contrast of every text and background pair and fails if one becomes hard to read.

**Render every screen** to PNG files, to review a design change:

```bash
STILLROOM_SNAPSHOTS=build/screens swift test --filter SnapshotTests
```

**Release:** set `CFBundleShortVersionString` in `App/Info.plist`, then push a matching tag such as `v0.1.0`. GitHub Actions tests, builds and publishes the DMG with its checksum.

**Rename the app:** change `AppIdentity.name` in `Sources/StillroomCore/AppIdentity.swift` and the names in `App/Info.plist`. A test checks that they match.

## Licenses

- **Stillroom's code:** [MIT](LICENSE).
- **The bundled engine and its libraries:** see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- **Model weights:** not included, and not covered by the MIT License. Each model has its own terms. In particular, **Qwen Image 2.1 Turbo is for research and evaluation only**. For commercial work, use FLUX.2 [klein] 4B, which is under the Apache License 2.0.

You are responsible for what you make. Only edit photos of people who have agreed to it.
