# SlidePilot Universal

[![CI](https://github.com/SlidePilot/SlidePilot-Universal/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/SlidePilot/SlidePilot-Universal/actions/workflows/ci.yml)

PDF presenter made for LaTeX Beamer slides: presenter and presentation views, notes, timer, pointer, drawing, curtain and remote control. One SwiftUI app for **macOS 26**, **iPadOS 26** and **iOS 26** (iPhone).

## Documentation
- [Feature catalog](docs/features.md): the app's features and their IDs
- [Architecture](docs/architecture.md)
- [Decisions (ADRs)](docs/decisions/)
- [User documentation](https://docs.slidepilotapp.com) (source in [site/](site/))

## Building
Requires Xcode 26 or later. Open `SlidePilot.xcodeproj` and run the `SlidePilot` scheme on "My Mac" or an iPad simulator. Signed builds use the project's own bundle ID and team from `Config/Shared.xcconfig`. To sign a fork with your own team, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your bundle ID prefix and team. See [CLAUDE.md](CLAUDE.md#build-and-test) for the exact build and test commands.

## Contributing
Please read [CONTRIBUTING.md](CONTRIBUTING.md) first.

## License
[GNU General Public License v3.0](LICENSE). See [ADR 0002](docs/decisions/0002-public-repo-english-gpl.md) for the contribution terms.
