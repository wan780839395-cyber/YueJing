# Original synthetic WOFF2 fixtures

From the `YueJing` repository root, with `PI_SCRATCH_DIR` set to the existing session scratch directory:

```powershell
node .\Tests\CWOFF2\fixtures\generate.mjs
node .\Tests\CWOFF2\fixtures\run.mjs 'C:\path\to\decoder.exe'
```

The first command is optional: it writes WOFF2 inputs and source SFNTs and checks the source SFNTs only. The second generates fresh inputs, invokes the given executable as `<exe> input.woff2 output.sfnt`, then reads its actual output. Neither script builds anything. Each run prints a new scratch directory; stdout/stderr from each decoder call share a per-case `.log`. Failures leave evidence, do not skip later cases, and make the runner exit nonzero. Use the single-process decoder CLI, not a build command or launcher. Node built-ins only; no external font, package, dictionary, or network access. Font bytes and Brotli settings are fixed (use the same Node/zlib version for byte-for-byte reproduction).

| Case | Outline tables | hmtx |
|---|---|---|
| `tt-null` | raw glyf + loca (version 3) | raw |
| `tt-glyf` | transformed glyf + loca (version 0) | raw |
| `tt-glyf-hmtx` | transformed glyf + loca | version 1 |
| `tt-null-glyf-hmtx` | raw glyf + loca | version 1 |
| `otf-cff` | raw CFF1, Type 2 charstrings | raw |

TTF glyphs are empty `.notdef`, a clockwise rectangle at (10,20)–(90,100), and a component translated by (+100,+40). A and B map to the two nonempty glyphs. Both hmtx bearing arrays are omitted in version 1; the decoder must recover bearings 0, 10 and 110 and repeat the final advance width (540). The mixed raw-glyf case must recover xMin without transformed glyph streams. It is not skipped or considered a pass if a decoder lacks this feature. The CFF font maps A to an independently authored counterclockwise path; its explicit charstring widths agree with hmtx.

`oracle.mjs` contains fixed semantic expectations. It parses directory extents, checks alignment, disjointness, table checksums (including the head exception), and the whole-font adjustment. For TTF it reads loca, contour endpoints, flags, coordinate deltas and the component reference/translation. For OTF it follows the CFF INDEX and Top DICT to actual Type 2 operators and points. The runner additionally checks exact preservation of null-transformed tables except the head adjustment. It does not require identical transformed glyf packing.

All requested combinations are generated. No transformed hmtx for CFF (no glyf xMin), CFF2, collections, variable fonts, hinting, additional hmtx flag permutations, or general-purpose font validation is claimed. No malformed inputs or crash reproduction cases.
