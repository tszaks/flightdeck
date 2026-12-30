# Packaging Flightdeck

Run the normal build for development. The distribution script makes a separate universal disk image for macOS 26 or later. Distribution uses the public bundle ID `app.flightdeck.launcher` and hardened runtime with Apple Events access. A local development build can have a different identity. Replacing that build may require fresh permission grants.

1. Run `bash scripts/soak.sh` on a Mac with Xcode 26 or later.
2. Set `FLIGHTDECK_DEVELOPER_ID` to your Developer ID Application identity and `FLIGHTDECK_NOTARY_PROFILE` to your own notarytool Keychain profile.
3. Run `bash scripts/distribute.sh`. This sends the signed disk image to Apple's notary service. The script checks both architectures, verifies signatures, staples and validates the ticket, checks Gatekeeper and writes a SHA-256 checksum. It does not publish a GitHub release.
4. Inspect the image and checksum in `dist/`. Test a clean install and review permissions before releasing to other users.

To install, open the DMG and drag Flightdeck to Applications. Launch it from there. The F icon appears in the menu bar. The default shortcut is Option–Space.
