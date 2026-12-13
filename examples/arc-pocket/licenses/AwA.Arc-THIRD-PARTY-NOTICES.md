# Third-Party Notices

AwA.Arc incorporates design systems, color palettes, motion physics, icon geometry, fonts, protocol schemas, algorithms, and third-party libraries from the following open-source projects.

---

## 1. Arc (`uiarc.dev`)

AwA.Arc adopts the visual design tokens, color preset definitions, spring motion language, and free component/block design patterns of [Arc](https://uiarc.dev).

```text
MIT License

Copyright (c) 2026 Elia Kuratli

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
```

---

## 2. AtomUI.Arc (`TKCode.Arc`)

AwA.Arc references and adapts the .NET architecture and implementations of [TKCode.Arc](https://github.com/AIDotNet/TKCode.Arc), including OKLCH/OKLab gamut mapping, `ArcDesignTokens`, spring solver (`Springs`/`MotionValue`), gesture physics (`RubberBand`/`MomentumProjector`), text primitives (`WordDiff`/`WordPacer`), `ArcCornerStyle`, `ArcPixelPresets`, StreamMark, Monaco/Monarch C# ports, Graphics3D, and A2UI 1.0 support.

```text
MIT License

Copyright (c) TKCode.Arc Contributors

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
```

---

## 3. AwAUI

AwA.Arc is built on [AwAUI](https://github.com/AwAUI/AwAUI) — the cross-platform C# UI engine, Tailwind v4 compiler, CVA helpers, OpenType/SVG rendering primitives, and desktop/headless hosts.

- **License:** MIT License
- **Copyright:** Copyright (c) AwAUI Contributors

---

## 4. Lucide Icons (`lucide-static`)

Icon SVG path geometry in `src/AwA.Arc.Core/Glyphs/ArcIcons.g.cs` (222 built-in 24×24 stroked icons) is generated from `lucide-static` v1.59.0 (https://lucide.dev).

```text
ISC License

Copyright (c) for portions of Lucide are held by Cole Bemis 2013-2026 as part of Feather (MIT).
All other copyright (c) for Lucide are held by Lucide Contributors 2026.

Permission to use, copy, modify, and/or distribute this software for any purpose with or
without fee is hereby granted, provided that the above copyright notice and this permission
notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH REGARD TO THIS
SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL
THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY
DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF
CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE
OR PERFORMANCE OF THIS SOFTWARE.
```

---

## 5. `@ant-design/colors`

The ten-step HSV palette derivation and dark-mode background mixing algorithm in `src/AwA.Arc.Core/Theme/ArcPaletteGenerator.cs` references [`@ant-design/colors`](https://github.com/ant-design/ant-design-colors).

- **License:** MIT License
- **Copyright:** Copyright (c) Ant Design Contributors

---

## 6. Sweetie-16 Palette & Pixel Font Stacks (`AwA.Arc.Themes.Pixel`)

- **Sweetie-16 Palette** — The light and dark 16-color palettes in `src/AwA.Arc.Themes.Pixel/ArcPixelPresets.cs` are inspired by the Sweetie-16 palette by GrafxKid (https://lospec.com/palette-list/sweetie-16), released into the Public Domain (CC0 1.0).
- **Pixel Font Family References** — `ArcPixelPresets` references `Silkscreen` (SIL Open Font License 1.1, Copyright (c) The Silkscreen Project Authors) and `VT323` (SIL Open Font License 1.1, Copyright (c) The VT323 Project Authors) in CSS font stacks with monospace system fallbacks; no font binaries are bundled in `AwA.Arc.Themes.Pixel`.

---

## 7. StreamMark & Markdown Ecosystem (`AwA.Arc.StreamMark*`)

### StreamMark

`src/AwA.Arc.StreamMark*` provides the incremental streaming Markdown engine and plugin architecture.

```text
MIT License

Copyright (c) 2026 StreamMark contributors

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
```

### `remend` (`vercel/streamdown`)

`src/AwA.Arc.StreamMark/Core/Remend/` is a modified C# port of `packages/remend` (v1.4.0) from [vercel/streamdown](https://github.com/vercel/streamdown) (sentinel URL scheme changed from `streamdown:` to `streammark:`; see `src/AwA.Arc.StreamMark/Core/Remend/DEVIATIONS.md`).

- **License:** Apache License, Version 2.0 (http://www.apache.org/licenses/LICENSE-2.0)
- **Copyright:** Copyright 2023 Vercel, Inc.

### LiveMarkdown.Avalonia

Backslash math delimiter handling (`\(...\)` / `\[...\]`) in `src/AwA.Arc.StreamMark` follows the approach of [LiveMarkdown.Avalonia](https://github.com/DearVa/LiveMarkdown.Avalonia).

- **License:** Apache License, Version 2.0

### RaTeX & KaTeX Fonts (`AwA.Arc.StreamMark.RaTeX`)

- **RaTeX** ([erweixin/RaTeX](https://github.com/erweixin/RaTeX)) — Native LaTeX math typesetting library (`libratex_ffi`), licensed under the **MIT License**.
- **KaTeX Fonts** ([KaTeX/KaTeX](https://github.com/KaTeX/KaTeX)) — 20 unmodified mathematical TrueType font files (`KaTeX_*.ttf`) are bundled under `src/AwA.Arc.StreamMark.RaTeX/Fonts/`. These font files are **NOT** licensed under the MIT License; they are licensed under the **SIL Open Font License, Version 1.1**:
  - Copyright (c) 2009-2010, Design Science, Inc. (www.mathjax.org)
  - Copyright (c) 2014-2018, Khan Academy (www.khanacademy.org), with Reserved Font Names `KaTeX_*`
  - Complete license text and notice ship in `src/AwA.Arc.StreamMark.RaTeX/Fonts/SIL-OFL-1.1.txt` and `src/AwA.Arc.StreamMark.RaTeX/Fonts/KaTeX-fonts-NOTICE.txt`.

### Mermaider (`AwA.Arc.StreamMark.Mermaid`)

`AwA.Arc.StreamMark.Mermaid` references the `Mermaider` NuGet package for pure-C# Mermaid diagram parsing and SVG layout.

- **License:** MIT License

### TextMateSharp, TextMateSharp.Grammars, Onigwrap & Oniguruma (`AwA.Arc.StreamMark.TextMate`)

`AwA.Arc.StreamMark.TextMate` references `TextMateSharp` and `TextMateSharp.Grammars` for incremental TextMate syntax highlighting.

- **TextMateSharp & TextMateSharp.Grammars** — MIT License, Copyright (c) 2021 Daniel Peñalba. Bundled grammars originate from Visual Studio Code (MIT License, Copyright (c) Microsoft Corporation) and upstream grammar repositories (MIT, Apache-2.0, BSD, and TextMate bundle licenses as documented in the package's `cgmanifest.json`).
- **Onigwrap** — Native P/Invoke wrapper for Oniguruma (MIT License, Copyright (c) 2024 Aikawa Yataro; derived from fluentCODE/onigwrap, MIT License, Copyright (c) 2015 Fluent Solutions).
- **Oniguruma** — Native regular expression library bundled by Onigwrap (BSD 2-Clause License, Copyright (c) 2002-2021 K.Kosako).

---

## 8. Visual Studio Code, Monaco Editor & Monarch (`AwA.Arc.Editor*`, `AwA.Arc.Monarch`, `AwA.Arc.Highlighting`)

`AwA.Arc.Editor`, `AwA.Arc.Editor.Controls`, `AwA.Arc.Editor.Lsp`, and `AwA.Arc.Monarch` port core code-editor subsystems (piece-tree text buffer, undo/redo, cursor/view model, commands, decorations, bracket pairs, diff algorithms, fuzzy filters, and Monarch tokenizer) from [Visual Studio Code](https://github.com/microsoft/vscode) (`src/vs/editor`, `src/vs/base`, `src/vs/platform`) and generate built-in Monarch language definitions (`src/AwA.Arc.Monarch/Languages/BuiltIn/`) from [monaco-editor](https://github.com/microsoft/monaco-editor) (`src/languages/definitions`). Each ported source file cites the upstream file path and commit hash.

"Visual Studio Code" and "Monaco" are trademarks/product names of Microsoft Corporation; AwA.Arc is not affiliated with or endorsed by Microsoft.

```text
MIT License

Copyright (c) 2015 - present Microsoft Corporation (Visual Studio Code)
Copyright (c) 2016 - present Microsoft Corporation (monaco-editor)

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
```

`AwA.Arc.Editor.Lsp` implements client-side protocol types conforming to the [Language Server Protocol (LSP)](https://microsoft.github.io/language-server-protocol/) specification (Microsoft Corporation, CC-BY-4.0 / MIT).

---

## 9. A2UI 1.0 Protocol (`AwA.Arc.A2UI`)

`AwA.Arc.A2UI` implements the [A2UI 1.0](https://a2ui.org) (Agent-to-UI) protocol renderer, validator, JSON Pointer (RFC 6901) data model, and component catalogs, including schema definitions under `src/AwA.Arc.A2UI/Protocol/Schemas/`.

- **License:** Apache License, Version 2.0 (http://www.apache.org/licenses/LICENSE-2.0)
- **Copyright:** Copyright (c) Google / A2UI Contributors

---

## 10. 3D Engine Algorithms & Codecs (`AwA.Arc.Graphics3D`)

### three.js

`AwA.Arc.Graphics3D` is an independent .NET implementation whose module layout, scene graph, PBR material/lighting formulas, `OrbitControls`, and tone-mapping curves (ACES Filmic, AgX, Khronos PBR Neutral) follow [three.js](https://threejs.org).

- **License:** MIT License
- **Copyright:** Copyright (c) 2010-2026 three.js authors

### Mapbox `earcut`

`ShapeTriangulator` implements the ear-clipping polygon triangulation algorithm of [Mapbox earcut](https://github.com/mapbox/earcut).

- **License:** ISC License
- **Copyright:** Copyright (c) 2016-2024 Mapbox

### `meshoptimizer`

`MeshoptDecoder` is a clean-room C# decoder following the `EXT_meshopt_compression` and `KHR_meshopt_compression` formats of [meshoptimizer](https://github.com/zeux/meshoptimizer).

- **License:** MIT License
- **Copyright:** Copyright (c) 2016-2026 Arseny Kapoulkine

### Google Draco

`DracoDecoder` (`src/AwA.Arc.Graphics3D/Loaders/Draco/`) is a clean-room C# implementation following the `KHR_draco_mesh_compression` bitstream specification and reference decoder of [google/draco](https://github.com/google/draco).

- **License:** Apache License, Version 2.0
- **Copyright:** Copyright The Draco Authors / Google

### Basis Universal

`Ktx2Decoder`, `BasisEtc1s`, `BasisUastc`, and `BasisUastcTables` (`src/AwA.Arc.Graphics3D/Imaging/Ktx2/`) implement KTX 2.0 ETC1S (BasisLZ) and UASTC LDR 4×4 decoding following the KTX 2.0 specification and [Basis Universal](https://github.com/BinomialLLC/basis_universal) reference transcoder (including UASTC lookup tables).

- **License:** Apache License, Version 2.0
- **Copyright:** Copyright Binomial LLC

### Zstandard (`zstd`)

`ZstdDecoder` (`src/AwA.Arc.Graphics3D/Imaging/Ktx2/ZstdDecoder.cs`) implements RFC 8878 Zstandard decompression checked against the educational decoder of [facebook/zstd](https://github.com/facebook/zstd).

- **License:** BSD 3-Clause License
- **Copyright:** Copyright (c) Meta Platforms, Inc. and affiliates

---

## 11. Optional Pluggable Backend Contracts (Not Bundled)

`AwA.Arc.Terminal`, `AwA.Arc.Pdf`, `AwA.Arc.Audio`, and `AwA.Arc.Video` ship pure-managed UI controls, backend contracts (`ITerminalBackend`, `IPdfBackend`, `IAudioBackend`, `IVideoBackend`), and built-in managed/simulated backends only. They do **not** bundle third-party native binaries. Applications that optionally connect native or browser backends such as `libghostty-vt` (MIT), PDFium (Apache-2.0 / BSD), `pdf.js` (Apache-2.0), or `miniaudio` (MIT-0 / Unlicense) must comply with the respective licenses of those libraries.

---

## 12. Development & Test Dependencies (Not Distributed in Library Packages)

- **xUnit.net** (`xunit`, `xunit.runner.visualstudio`) — Apache License, Version 2.0
- **Microsoft.NET.Test.Sdk** — MIT License
