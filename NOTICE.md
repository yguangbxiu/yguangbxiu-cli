# Third-party notices

## Upstream

YguangbxiuCli is a downstream fork of **kooky**
(<https://github.com/iAmCorey/kooky>), released under the MIT license. The
original notice — `Copyright (c) 2026 kooky contributors` — is retained
verbatim in [LICENSE](LICENSE), because the MIT terms require it in every copy
and substantial portion of the software, modified or not. Changes made since
the fork are Copyright (c) 2026 yguangbxiu.

YguangbxiuCli bundles or links the following third-party projects. Each
retains its upstream license; nothing here is dual-licensed under
YguangbxiuCli's MIT.

## Bundled in the source tree

### Onest (font)
- Source: <https://github.com/google/fonts/tree/main/ofl/onest>
- Designer: Martín Sznaider, Indian Type Foundry
- License: SIL Open Font License 1.1
- File: `Sources/YgbxKit/Resources/Fonts/Onest.ttf`
- License text: `Sources/YgbxKit/Resources/Fonts/OFL-Onest.txt`

### JetBrains Mono (font)
- Source: <https://github.com/JetBrains/JetBrainsMono>
- License: SIL Open Font License 1.1
- File: `Sources/YgbxKit/Resources/Fonts/JetBrainsMono-Regular.ttf`
- License text: `Sources/YgbxKit/Resources/Fonts/OFL-JetBrainsMono.txt`

### Shiki terminal theme palettes
- Source: <https://github.com/shikijs/shiki/tree/main/packages/themes>
- Package: `@shikijs/themes` 3.23.0
- License: MIT
- Use: background, foreground, cursor, selection, and 16-color ANSI tables in
  `Sources/YgbxKit/Resources/themes/` Ghostty theme files

Copyright (c) 2021 Pine Wu
Copyright (c) 2023 Anthony Fu <https://github.com/antfu>

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

### lobe-icons (brand PNGs)
- Source: <https://github.com/lobehub/lobe-icons>
- License: MIT
- Files: `Sources/YgbxKit/Resources/Icons/{claudecode,codex,gemini,opencode,amp,cursor,githubcopilot,grok,antigravity,kimi,kiro,deepseek}.png`

### Pi logo (brand PNG)
- Source: <https://pi.dev> (press kit)
- Owner: Earendil Inc.
- License: MIT
- File: `Sources/YgbxKit/Resources/Icons/pi.png`

### Droid logo (brand PNG)
- Source: <https://factory.ai> (site favicon)
- Owner: Factory AI, Inc.
- File: `Sources/YgbxKit/Resources/Icons/droid.png`

### Oh My Pi logo (brand PNG)
- Source: <https://omp.sh> (site favicon)
- Owner: <https://github.com/can1357/oh-my-pi> — MIT
- File: `Sources/YgbxKit/Resources/Icons/omp.png`

### Reasonix logo (brand PNG)
- Source: <https://reasonix.io> (site favicon)
- Owner: <https://github.com/esengine/DeepSeek-Reasonix> — MIT
- File: `Sources/YgbxKit/Resources/Icons/reasonix.png`

### Zstandard decoder (zstd)
- Source: <https://github.com/facebook/zstd> v1.5.7 (`build/single_file_libs/zstddeclib.c`,
  decompression-only amalgamation)
- License: BSD (upstream is dual-licensed BSD / GPLv2; used under the BSD option)
- Copyright (c) Meta Platforms, Inc. and affiliates
- Files: `Sources/CZstd/zstddeclib.c`, `Sources/CZstd/include/czstd.h`
- License text: `Sources/CZstd/LICENSE`
- Use: read DSH session logs (`session.vN.jsonl.zstd`, concatenated
  Zstandard frames) for the Session History list (`DshSessionStore.swift`)

## Pulled at build time

### libghostty
- Source: <https://github.com/ghostty-org/ghostty>
- License: MIT
- Distribution: prebuilt `GhosttyKit.xcframework` fetched by `scripts/setup-libghostty.sh` into `Vendor/` (gitignored)

### Sparkle
- Source: <https://github.com/sparkle-project/Sparkle>
- Version: 2.10.1
- License: MIT
- Use: in-app auto-update. Prebuilt `Sparkle.xcframework` fetched by
  `scripts/setup-sparkle.sh` into `Vendor/` (gitignored) and bundled into the
  app's `Contents/Frameworks/`; `scripts/build-app.sh` trims the fat binaries
  to the arm64 slice and drops unused headers/localizations before re-signing.
