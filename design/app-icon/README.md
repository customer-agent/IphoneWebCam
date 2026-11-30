# App icon source

`foreground.png` is the latest supplied transparent camera artwork, preserved
byte for byte. Its SHA-256 is
`1290ec5376b67e01ee0952efdbc289de925046fa2bd1bfac9ca63e5ca09d5e5a`.

The iOS 13-compatible default icon uses this foreground over an opaque neutral
dark gray (`#1C1C1E`). It retains the source canvas, proportions, lens, body and
red recording indicator. The old blue gradient background is not used.
The transparent source remains separate from the flattened installable icons;
this does not make the iOS 13 Home Screen icon transparent to the wallpaper.

On a Mac with Xcode, regenerate every size declared by the existing asset catalog:

```bash
swift scripts/generate_app_icons.swift
```

The script only composites and resizes the source, exports sRGB PNGs without an
alpha channel, and leaves corner masking to the system. Commit the source,
script and generated `AppIcon.appiconset/*.png` files together.
