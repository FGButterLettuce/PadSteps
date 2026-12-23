# Setup

You need a Mac with Xcode, an iPhone, a paid Apple Developer team, and both devices
signed in to the same iCloud account.

## 1. Google

In your own Google Cloud project, enable the **Google Health API**, set up the OAuth
consent screen, and create one OAuth client of type **Desktop app**. Download its JSON.

The Mac asks for these scopes:

```text
https://www.googleapis.com/auth/googlehealth.activity_and_fitness.readonly
https://www.googleapis.com/auth/googlehealth.activity_and_fitness.writeonly
https://www.googleapis.com/auth/googlehealth.health_metrics_and_measurements.readonly
```

Sign-ins for a project in Google's testing mode can expire quickly.

## 2. Your settings

```sh
brew install xcodegen
mkdir -p .local
cp config/settings.example.json .local/settings.json      # your team and bundle IDs
cp ~/Downloads/client_secret_*.json .local/desktop-oauth.json
make configure
open PadSteps.xcodeproj
```

`.local/` and the generated project are ignored by Git.

## 3. Build

Run **PadStepsMac** on the Mac that sits near the pad and **PadStepsPhone** on your
iPhone. Xcode adds the HealthKit and iCloud capabilities to your bundle IDs.

- Mac: allow Bluetooth, then click **Connect Google Health**.
- iPhone: open the app and allow Steps.

## 4. Try it

Walk for a few minutes and stop with the remote. The walk appears on the Mac at once.
It gets a green tick when Google has it, which can wait for your Fitbit to sync.
Then open PadSteps on the iPhone.

## Updating from 0.3

Update both apps together and keep the same bundle IDs. Your walks carry over, and
the old file is kept as `state-v1.json` in
`~/Library/Application Support/PadSteps/`. Walks that were stuck in review are checked
again automatically if they are less than 30 days old.
