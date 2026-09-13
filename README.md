# Multicam Angle Colorizer

> Part of [PostFlows](https://github.com/postflows) toolkit for DaVinci Resolve

Colorize multicam timeline clips by angle using Resolve clip colors.

## What it does

Scans the current timeline (video and audio tracks) for multicam angle clips and colorizes them by detected angle, using Resolve's clip colors.

Angle detection is name-based and works with mixed naming conventions on the same timeline:

- **`<Multicam clip name> - <Angle name>`** — the naming DaVinci Resolve produces when the multicam clip's angle naming mode is set to Angle / Camera / Clip / File. Everything after the first `" - "` is read as the angle name, whatever it is — numbered (`Angle 2`) or arbitrary (`Wide`, `Close`, `Stage Left`, an operator's name, etc).
- If that name contains a known numbered keyword (`Angle N`, `Cam N`, `Video N`, `Audio N`, `AN`), the **number** becomes the grouping key — so `Angle 2`, `Cam 2` and `Audio 2` are recognized as the same angle even though the wording differs. This is what keeps a fixed audio track (recorded from one camera, not switching in sync with video) correctly grouped with the matching video angle.
- Otherwise, the plain clip name is used as the angle identifier, case-insensitively — which is what lets positional/arbitrary names work without any number at all.
- Clips with no separator and no number fall back to using the whole clip name.

The UI lists every detected angle (up to 10 visible rows at once) with a checkbox, the detected angle name, and a color picker:

- All found angles are checked by default, each assigned a unique color from the palette.
- Uncheck any angle to skip it, or change its color from the dropdown.
- If more than 10 angles are found, any of them can still be picked from the dropdown on a visible row.

Video and audio clips are scanned together into one shared list — there's no separate mode for audio vs. video.

## Requirements

- DaVinci Resolve 18+
- Open project and timeline

## Installation

Copy the script to:

- **macOS:** `~/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/`
- **Windows:** `C:\ProgramData\Blackmagic Design\DaVinci Resolve\Fusion\Scripts\`

## Usage

1. Open a multicam timeline and run the script.
2. Review the detected angles — uncheck any you want to skip, adjust colors if needed.
3. Click **Colorize**.

## License

MIT © PostFlows
