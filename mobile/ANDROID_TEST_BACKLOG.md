# Android checks to run when a phone is available

These checks are pending. Keep the real app installed. Use a separate QA application ID and namespace with synthetic media and isolated storage. See [device QA isolation](TESTING_STRATEGY.md). Never clear the regular app or run destructive recovery tests against a personal account.

## UX 3 · Photo viewer

Local verification at [a235189](https://github.com/harshitpal175786/infinityvault/commit/a235189) passed strict analysis and 64 tests. The ARM64 debug APK built. A profile APK installed under the QA package, but the connection dropped before usable measurements came back. The regular app has not received this update.

- [ ] Run `tool/photo_profile.dart` in the QA profile build. Capture all 20 IVPHOTO opens and the final result. Separate first renders from screen-sized renders, cold from warm, and local files from cached and simulated downloads. Check hashes and both prefetch policies. The fixture uses a synthetic 100 ms delay.
- [ ] Exercise real gallery taps, fast swipes, reverse direction, pinch, double-tap, swipe down and the details sheet. Verify no stale image or blank transition. Check large portrait, landscape and rotated originals, uppercase extensions, unavailable files, low storage and offline retry.
- [ ] Measure peak and post-close memory and verify active viewer and editor files survive cache pressure. Verify editing a remote image fetches the original, saves a separate full-size copy, and cancellation leaves the original checksum unchanged.
- [ ] With an approved Telegram fixture, confirm prioritization and deduplication, downloaded SHA-256, retry after network loss and no speculative transfers on mobile data or metered Wi-Fi. Verify Android network detection on real networks. The simulated check does not cover these.
- [ ] Install the intended regular APK with `adb install -r` after confirming package identity and recording the first-install timestamp. Verify the timestamp is unchanged, cold start succeeds on the first tap and Telegram reconnects. Repeat opening during a scheduled backup.

## UX 4 · Video

- [ ] Run formatting checks, strict analysis, Flutter tests and the ARM64 build. Verify the Media3 dependencies, Android provider and the Dart channel compile together.
- [ ] Measure first frame and seek time for large remote MP4s with metadata at both ends, MOV and MKV. Record bytes transferred before playback. Seek beyond the current buffer and reverse rapidly. Measure whether in-flight reads finish after a seek or close. Verify stale results are ignored, missing byte ranges never render, and unsupported sources use complete-file fallback.
- [ ] Check network loss, timeouts, corrupt files, retry, app backgrounding, switching pages and closing during reads. Verify no lingering players or file descriptors.
- [ ] Generate landscape and portrait previews on hardware. Check MP4 metadata placement for fast start, H.264/AAC output, dimensions, audio sync, low storage, interrupted export and recovery. Compare original hashes before and after. Verify switching between preview and original keeps position, play state and mute.
- [ ] Record device, build, results and remaining issues in [project status](PROJECT_STATUS.md) before marking either phase passed.
