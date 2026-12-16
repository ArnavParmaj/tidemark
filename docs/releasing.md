# Releasing Tidemark

Releases are built, signed and published by [`.github/workflows/release.yml`](../.github/workflows/release.yml) when a version tag is pushed. Signing uses our own self-signed certificate (see [architecture §12](architecture.md)); there is no Apple Developer account.

## Once: the release keys
1. On your Mac, with Homebrew's `openssl@3` installed:
   ```bash
   scripts/make-release-keys.sh ~/TidemarkReleaseKeys
   ```
   This writes the code-signing certificate and the Sparkle update key into that folder (never inside the repo). The Sparkle key is also kept in your login keychain.
2. **Back the folder up** (an encrypted disk or a password manager).
   - If the certificate is lost, every user grants Full Disk Access again.
   - If the Sparkle key is lost, installed copies can no longer update themselves.
3. Run the `gh secret set` / `gh variable set` lines the script prints. They store:
   - the private keys as repository secrets
   - the certificate's SHA-1 as the `RELEASE_CERT_SHA1` variable; the workflow refuses to sign with any other certificate
   - the Sparkle public key as `SPARKLE_PUBLIC_KEY`, which goes into the app

## Every release
1. Set `MARKETING_VERSION` in `apps/macos/project.yml` (for example `0.2.0`) and merge it to `main`.
2. Tag that commit and push the tag:
   ```bash
   git tag v0.2.0 && git push origin v0.2.0
   ```
3. The workflow then:
   - checks the tag matches `MARKETING_VERSION`
   - builds for Apple silicon and signs the app as the last step
   - verifies the signature and that it belongs to our certificate
   - packs a DMG with an Applications shortcut
   - signs it for Sparkle and writes `appcast.xml`
   - publishes a GitHub Release with the DMG, its `.sha256` and the appcast

   The build number is the number of commits, so it always grows.
4. Bump the Homebrew cask in [`homebrew-tidemark`](https://github.com/ArnavParmaj/homebrew-tidemark): set `version` and `sha256` in `Casks/tidemark.rb` (the hash is in the release's `.dmg.sha256`), then run `brew audit --cask --online arnavparmaj/tidemark/tidemark` and push. Installed copies update through Sparkle; the cask only matters for new installs.
   <!-- shortcut: manual bump, automate in release.yml once releases are frequent (needs a token that can push to the tap repo) -->

The app finds updates at `https://github.com/ArnavParmaj/tidemark/releases/latest/download/appcast.xml`. That link only follows full releases, so never publish a release as a pre-release.

## Checking the pipeline without the keys
Pull requests that change the release files run the same workflow as a dry run, with throwaway keys made inside the job. Its DMG, checksum and appcast are uploaded as the `tidemark-dry-run` artifact.

`scripts/release.sh` also runs locally with any `.p12`; see the comment at its top. It uses a temporary keychain and never touches your login keychain.

## How updates reach users
The app checks the appcast with [Sparkle](https://sparkle-project.org) and verifies each update against the public key built into it. `scripts/release.sh` refuses to build without that key, so no release can ship unable to update itself.

Debug and contributor builds carry no key and never check.
