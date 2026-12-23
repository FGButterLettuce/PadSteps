<p align="center"><img src="assets/brand/github-hero.png" alt="PadSteps. Your desk walk, counted." width="100%"></p>

<p align="center">
  <a href="https://github.com/FGButterLettuce/PadSteps/actions/workflows/checks.yml"><img src="https://github.com/FGButterLettuce/PadSteps/actions/workflows/checks.yml/badge.svg" alt="Checks"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-153D32" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-153D32" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/iOS-17%2B-153D32" alt="iOS 17 or later">
  <img src="https://img.shields.io/badge/status-preview-D6F281?labelColor=153D32&color=D6F281" alt="Preview software">
</p>

PadSteps counts your desk walks. Your wrist tracker misses them because your
hands stay on the keyboard. Your walking pad doesn't.

1. **Walk.** The Mac app reads the pad over Bluetooth. It notices when you start and stop.
2. **Google Health gets the workout.** If Fitbit already recorded part of the walk,
   only the missing part is added, with your Fitbit heart rate.
3. **Apple Health gets the steps.** The iPhone app adds only the steps Google missed.

There is nothing to review, confirm or repair. If something is late or offline,
PadSteps tries again by itself.

**Preview, build it yourself.** Tested with one Sperax P2 Max and one Fitbit Air.
There is no App Store version. See [setup](docs/SETUP.md).

## Everyday use

- Keep the Mac awake near the pad with PadSteps running, and close SPX Fitness.
- Start and stop with the pad's remote.
- Open PadSteps on the iPhone when you want the steps in Apple Health.

A green tick means the walk is saved. A clock means it is waiting, and says why.

**Using Bevel?** Keep both Google Health and PadSteps on as step sources, and hide
the extra Google Health source named after your iPhone.

## How it stays correct

- The pad's own counter is used. Steps are never estimated.
- PadSteps compares each walk with what Google has **now**, and adds what is missing.
  If Fitbit reports late, PadSteps replaces its own workout, never one it didn't create.
- Each walk has one fixed ID in Apple Health, so it can't be added twice.
- Walks are rechecked for three days, and walks still waiting for up to 30.
- If heart rate hasn't arrived after a day, the walk is saved without it.
- If the pad disappears for ten minutes, the walk ends at its last reading.

## Privacy

There is no PadSteps server and no analytics. Walks go from your Mac to your Google
Health account, and step counts go to your iPhone through your private iCloud.
Google sign-in stays in the Mac's Keychain. The pad can only be read, never controlled.

Apple doesn't allow App Store apps to keep health data in iCloud, so this design is
for personal builds only.

## Code

```text
Sources/PadStepsCore/   Reading the pad, recording walks, finding what's missing
apps/macOS/             Mac app: Bluetooth, Google Health
apps/iOS/               iPhone app: Apple Health
```

[Setup](docs/SETUP.md) · [Pad protocol](docs/PROTOCOL.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Brand](docs/BRAND.md)

Independent community software. Not affiliated with Sperax, Fitbit, Google, Apple
or Bevel. Code and artwork are under the [MIT license](LICENSE).
