# The `.mdp` file format (FireAlpaca / MediBang Paint)

This format was reverse-engineered from files saved by FireAlpaca. All integers are **little-endian uint32**.
"Verified" means it has been confirmed against real files. Anything listed under
[Not yet verified](#not-yet-verified) is inferred, and for those features the renderer shows the embedded
thumbnail instead of guessing. `tools/mdp_inspect.py` dumps this structure for any file.

## 1. File header (20 bytes)

| Offset | Size | Field     | Value                      |
|-------:|-----:|-----------|----------------------------|
| 0      | 8    | magic     | `"mdipack\0"`              |
| 8      | 4    | unknown   | `0` so far                 |
| 12     | 4    | xmlLength | length of the XML block    |
| 16     | 4    | binLength | length of the binary block |

`20 + xmlLength + binLength == fileSize`.

## 2. XML block (`xmlLength` bytes, UTF-8, at offset 20)

```xml
<Mdiapp width="720" height="1280" dpi="72" checkerBG="true" bgColorR="255" bgColorG="255" bgColorB="255">
  <Thumb width="144" height="256" bin="thumb" />
  <Layers active="1">
    <Layer ofsx="0" ofsy="0" width="720" height="1280" mode="normal" alpha="255" visible="true"
           clipping="false" masking="false" id="0" parentId="-1" name="Layer1"
           binType="2" bin="layer0img" type="32bpp" />
    ...
  </Layers>
</Mdiapp>
```

* `Layer` elements are listed **bottom → top**, and each folder comes **after** its children.
* `bin` names the PAC chunk that holds the pixels.
* `type` is `32bpp` (pixels), `folder`, or `text`.
  * **Folders** have a `bin` name, but no chunk exists for it. Children point at their folder through
    `parentId` (`-1` = top level). `mode="through"` is pass-through, the default; `mode="normal"` composites
    the folder's contents as a group first.
  * **Text layers** store the rendered text as ordinary tiles sized to the text box. They're positioned at
    (`tofsx`, `tofsy`), not (`ofsx`, `ofsy`), which are 0. They also carry `font`, `rotRad`, `color` and a
    `<Line text="…"/>` child, so they aren't self-closing.
* `mode` uses short names: `normal`, `mul`, `dark`, `diff`, `color`, `hue`, `softlight`, and `through` for folders.
* `checkerBG="false"` (the usual case) means the canvas is filled with `bgColorR/G/B`, and `"true"` means transparent.

## 3. Binary block: `PAC ` chunks until EOF

Each chunk has a 132-byte header:

| Offset | Size | Field       | Notes                                      |
|-------:|-----:|-------------|--------------------------------------------|
| 0      | 4    | tag         | `"PAC "`                                   |
| 4      | 4    | totalLength | header + payload (= 132 + dataLength)      |
| 8      | 4    | compression | `1` = whole payload is zlib, `0` = stored  |
| 12     | 4    | dataLength  | payload bytes on disk                      |
| 16     | 4    | rawLength   | payload bytes after decompression          |
| 20     | 48   | reserved    | all zero so far                            |
| 68     | 64   | name        | NUL-padded ASCII, e.g. `thumb`, `layer0img` |

The next chunk starts at `chunkStart + totalLength`. The last chunk ends exactly at EOF.

### 3a. Thumbnail chunk (`<Thumb bin=…>`)

* `compression = 1` (zlib).
* Decompresses to `thumbW × thumbH × 4` bytes: **BGRA, straight alpha**, top-down rows, no padding.
* The thumbnail is flattened (all layers merged) and at most 256 px on its longest side.

### 3b. Layer chunk, `binType="2"` (tiled)

The chunk itself is stored (`compression = 0`). Its payload is:

```
uint32 tileCount
uint32 tileSize                       // 128 so far
repeat tileCount:
    uint32 tileX                      // column index
    uint32 tileY                      // row index
    uint32 method                     // 0 = zlib (only value seen)
    uint32 length
    byte   zlib[length]
    byte   pad[(4 - length % 4) % 4]  // 4-byte alignment
```

* Each tile inflates to `tileSize² × 4` bytes: **BGRA, straight (non-premultiplied) alpha**.
  This is confirmed because many pixels have a color channel greater than their alpha, which can't happen in premultiplied data.
* A tile goes at `(tileX × tileSize, tileY × tileSize)` inside the layer's `width × height` rect, and that rect sits at
  (`ofsx`, `ofsy`) on the canvas. Edge tiles are stored full size and cropped.
* **Fully transparent tiles are left out.** Sparse layers store fewer tiles than the full grid, and an
  empty layer's payload is just `tileCount = 0` (4 bytes).

Check: `build/mdprender --compare *.mdp` renders each file and compares it with its embedded thumbnail.
In a set of 99 real files, 85 match within 5/255 per channel. Most of the rest is just a difference in
how the image is shrunk.

## Not yet verified

The renderer falls back to the embedded thumbnail for:

* `type="8bpp"` / `"1bpp"` layers (their tiles don't inflate to `tileSize² × 4` bytes)
* `binType` values other than 2
* layers with `masking="true"`. What this attribute (and `maskingType`) does hasn't been confirmed; it's assumed to be some kind of mask
* blend-mode names other than those in `MDPDocument.blendMode(_:)`

* rotated text layers (`rotRad` ≠ 0)

These are rendered on a best-guess basis:

* blend modes are mapped to the closest CoreGraphics mode. Names not yet seen in a file (`add`, `screen`,
  `overlay`, `light`, `burn`, `dodge`, …) are guesses based on the short-name pattern.
* a clipping layer is masked by the nearest non-clipping layer (or folder) below it. When that's a folder,
  FireAlpaca seems to use its contents' pixel alpha before layer opacity, which isn't replicated, so
  colors can differ slightly there.

Sample files that use these features are very welcome. Open an issue and attach one.
