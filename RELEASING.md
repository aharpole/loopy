# Releasing Loopy

Local builds use ad hoc signing. For distribution, install full Xcode, authenticate GitHub CLI and check your Developer ID Application identity with `security find-identity -v -p codesigning`. Set SIGN_IDENTITY to override the default fingerprint. Create the notarytool Keychain profile interactively with `xcrun notarytool store-credentials notarytool` and test with `xcrun notarytool history --keychain-profile notarytool`. Override with NOTARY_PROFILE.

1. Increase CFBundleVersion and CFBundleShortVersionString in Resources/Info.plist. Commit and push a clean main branch.
2. Run `script/release.sh` to build a universal app, submit it to Apple, staple it and verify the final ZIP and signed feed. Use a fresh build/vVERSION directory. Inspect the extracted app under check and test video export.
3. Publish the verified files together with the command below, substituting the new version. Alternatively use `script/release.sh --publish` in step 2 for a single run that also publishes.

```sh
version=1.0
gh release create "v$version" "build/v$version/Loopy-$version.zip" "build/v$version/appcast.xml" --target "$(git rev-parse HEAD)" --generate-notes --latest
```

Verify anonymous access to both assets and check for updates from the previous signed app. Keep the latest stable release at https://github.com/aharpole/loopy/releases/latest/download/appcast.xml and keep versioned ZIP URLs immutable. To halt rollout mark the previous stable release latest. Ship a corrected build with a higher build number for users already updated.

## Recovery

Import the backed-up Developer ID identity into Keychain Access. Restore the original Sparkle key on a clean machine with `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account com.loopy.gifstudio -f FILE` after resolving Swift packages. Compare the output with -p instead of -f FILE to SUPublicEDKey. Stop on mismatch. Keep the key and import credentials private.
