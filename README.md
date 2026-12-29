# MetAfter

Bluetooth-proximity professional networking, **local-first**: discovery and
connections happen device-to-device over BLE, all user data lives on the phone
(SQLite + Keychain/Keystore), and the cloud is only an identity + E2E-encrypted
transport layer.

**Start here:**

- [docs/GUIDE.md](docs/GUIDE.md) — implementation guide: what was built, how
  every flow works, how to run it, verification status, known limitations.
- [docs/DESIGN_SPEC.md](docs/DESIGN_SPEC.md) — the Figma-derived product spec
  (screens, states, animation inventory).
- [`../metafter-backend/ARCHITECTURE.md`](../metafter-backend/ARCHITECTURE.md)
  — system architecture (BLE protocol, E2E crypto, transport-only cloud).
- [`../metafter-backend/docs/DEPLOYMENT.md`](../metafter-backend/docs/DEPLOYMENT.md)
  — the server that is running now, how to build the apps for it, open items.

## Project layout

```text
lib/
  main.dart / main_dev.dart / main_uat.dart / main_local.dart   # flavor entrypoints
  core/
    domain/       # Shared value objects (ProfileCard, Encounter, ChatMessage…)
    crypto/       # Identity keys, sealing, signing, BLE ephemeral ids
    db/           # sqflite schema + reactive repositories
    proximity/    # ProximityEngine: BLE (real) + Simulated (local/dev) engines
    transport/    # E2E envelope, relay client (MQTT + mailbox REST)
    services/     # Session/Connection/Message orchestration + AppServices locator
    auth/         # Email-code sign-in and tokens
    face/         # Face scan guidance and verification
    config/       # EnvironmentConfig per flavor
    network/      # Dio client, verification API
    theme/ widgets/ utils/
  features/
    onboarding/ signup/ home/     # every screen wired to the service layer
```

## Run

```bash
flutter pub get

./run-local.sh                    # or run-dev.sh, run-uat.sh, run-prod.sh
flutter run --flavor dev -t lib/main_dev.dart --dart-define=API_HOST=192.168.1.20:8443
```

The app needs one setting: the host of its server. Put each flavor's host in
`lib/core/config/environment_config.dart` (all four are still empty) or pass
`API_HOST` as above. For a server with a private certificate, also pass
`EXTRA_CA_B64`; see `../metafter-backend/deploy/README.md`.

Nearby people are simulated while the in-app "Demo Content" switch is on, and
real Bluetooth otherwise, in every flavor.

Quality gates: `flutter analyze` and `flutter test`. To run the app's networking
code against a real server:

```bash
cd ../metafter-backend && KEEP=1 deploy/smoke.sh        # starts one on :8443
docker cp metafter-smoke-proxy-1:/data/caddy/pki/authorities/local/root.crt /tmp/
cd ../metafter-app && flutter test test/live \
  --dart-define=API_HOST=localhost:8443 \
  --dart-define=MAILPIT=http://localhost:8425 \
  --dart-define=EXTRA_CA_B64=$(base64 < /tmp/root.crt | tr -d '\n')
docker compose -p metafter-smoke down -v
```

To sign in through the real app on an emulator, against the local stack
(`docker compose up` in `../metafter-backend/deploy`, with the `dev` profile):

```bash
CA=$(docker exec metafter-proxy-1 cat /data/caddy/pki/authorities/local/root.crt | base64 | tr -d '\n')
adb reverse tcp:8443 tcp:8443 && adb reverse tcp:8425 tcp:8425   # Android only
flutter drive --flavor local -d <device> \
  --driver test_driver/integration_test.dart --target integration_test/sign_in_test.dart \
  --dart-define=API_HOST=localhost:8443 --dart-define=MAILPIT=http://localhost:8425 \
  --dart-define=EXTRA_CA_B64=$CA
```

Use Flutter 3.38: the Android build does not work with 3.50 yet. On Apple Silicon
the iOS app needs a simulator with iOS 18 or older (ML Kit has no arm64 simulator
build), no `--flavor`, and must be started without `--start-paused`.

## Build flavors

See `BUILD_INSTRUCTIONS.md`, `BUILD_FLAVORS_GUIDE.md`, and the various
`build-*.sh` scripts at the repo root.

## Renaming reminder

The Dart package name is `metafter`. Android `applicationId` and iOS bundle
identifier still reference the previous project — update them under
`android/app/build.gradle.kts` and the Xcode project before publishing.
