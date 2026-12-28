# Contributing

Bug reports and pull requests are welcome. For a large change, open an issue first so we can agree on the approach.

## Setup

Follow [Getting started](README.md#getting-started). Keep your signing team, bundle ID and entitlement changes out of pull requests.

## Before you open a pull request

1. Run `bash Tests/run.sh` on macOS. It needs Xcode and Python 3, and uses no real credentials.
2. Put shared logic in a `Core` subfolder and iPad views in `Features`. See [Source layout](README.md#source-layout).
3. Add a check for new logic in `Tests/*Checks.swift`.
4. For interface changes, try the app on an iPad or in Simulator and attach a screenshot.

The app is for students aged 12 to 18. Keep wording plain, and keep every AI change visible and undoable.

Never include API keys, tokens or anyone's personal details in code, tests, issues or screenshots.

Contributions are licensed under the [MIT License](LICENSE).
