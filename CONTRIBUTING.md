# Contributing

Start with a small issue describing the behavior, expected result, hardware model
and platform versions. Reproduce with synthetic data before sharing logs.

```sh
swift test
python3 scripts/check_public_tree.py
python3 scripts/configure.py --ci
```

The Xcode schemes are `PadStepsMac` and `PadStepsPhone`. The `--ci` configuration
only compiles; real testing needs your own Google project, a phone and a pad.

Keep it simple: compare with what Google and Apple Health hold now instead of
remembering what was sent, and don't ask the user to fix what the app can retry.
Changes to recording, heart rate or syncing need a shared-core test. Never change how
Apple Health step IDs are made, because every past walk would be added again. Keep
motor commands out.

For new hardware, report the model and synthetic/identity-free protocol facts.
Do not upload raw personal BLE captures by default. Hardware compatibility should
remain a specific verified claim, not an assumption based on a similar name.

Submit changes under the repository's MIT license. Third-party code and assets
must retain their original license and attribution.
