# Brand images

Images of the SlidePilot logo for places outside the app. They reuse the glyph and colors of the [app icon](../app-icon/README.md), so they stay in step with it.

| File | Use |
|---|---|
| `icon-light.svg`, `icon-dark.svg` | Logo at the top of the repository README (light and dark GitHub theme) |
| `org-avatar.svg`, `org-avatar.png` | Profile picture of the SlidePilot GitHub organization (1024 × 1024, full square: GitHub rounds the corners) |

## Updating

The SVGs are generated from `SlidePilot/Resources/AppIcon.icon/Assets`. After a change to the icon, run from the repository root:

```sh
python3 -I docs/design/brand/make-brand.py
xcrun swiftc docs/design/brand/render-png.swift -o build/render-png
build/render-png docs/design/brand/org-avatar.svg docs/design/brand/org-avatar.png 1024
```

Then upload `org-avatar.png` in the organization settings (Settings > General > Profile picture).
