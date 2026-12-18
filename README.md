# Network

Landscape puzzle/sim game about keeping a small backend online as traffic grows.
Flutter app `com.teknescript.network` by TekneScript.

Rebuild of the old `Appamania/network` game. Rules live in a shared Dart package
(`packages/network_sim`) that runs on the phone and, compiled to JS, on the
server, which replays every run before paying any reward.

## Layout (planned)

```
app/                 Flutter app
packages/network_sim rules, seeded RNG, replay, verify
packages/network_content level data and validation
functions/           Firebase Cloud Functions (TypeScript)
tool/                bots, goldens, sim JS build, release scripts
```

## Rules for contributors

- `main` takes squash-merged PRs only, from short `feat/` or `fix/` branches.
- Any game-rule change goes into `network_sim`, raises `rulesVersion` and
  ships fresh golden replays.
- No secrets in git: Firebase config files, keystores, real ad unit ids,
  Shorebird tokens and signing keys stay out of the repo.
