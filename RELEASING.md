# Releasing TurtleSonic

Pushing to `main` runs `.github/workflows/release.yml` on GitHub Actions. It runs the unit tests, builds a Release `TurtleSonic.app`, packages it as `TurtleSonic-<version>.dmg`, and creates a **draft** GitHub Release for `v<version>`. Nothing is public until you open the draft under **Releases** and press **Publish release** (that is also when the `v<version>` tag is created); or delete the draft to discard it.

**The version comes from `MARKETING_VERSION`** (app target in the Xcode project). A quick check job reads it first; if `v<version>` already has a release or draft, the workflow stops there and the macOS build never starts, so only a new version triggers a build. Only pushes to `main` run the workflow, so other branches never release. A release is: bump the version + CHANGELOG, push to `main`. (Pushes that only change `.md` files don't run the workflow at all.)

## One-time setup

1. The repository is https://github.com/LyndseyWilson/TurtleSonic (public). Point this checkout at it:
   ```bash
   git remote add origin https://github.com/LyndseyWilson/TurtleSonic.git
   ```
   GitHub created the repo with an initial commit (the GPL `LICENSE`), which your local history doesn't have yet. Before the first push, fetch it and put your commits on top of it (`git fetch origin`, then `git rebase origin/main`), otherwise the push is rejected. This checkout's `.gitignore` already excludes `xcuserdata/`, `.DS_Store` and `build/`.
2. In the repo's **Settings → Actions → General**, make sure Actions are enabled. The workflow requests `contents: write` itself, so no other change is needed unless your organization restricts it.
3. Push to `main`. The first run appears under the **Actions** tab; the release appears under **Releases**.

## Cutting a release

1. Bump `MARKETING_VERSION` (both Debug and Release of the app target) and add a section to `CHANGELOG.md` headed `## [x.y.z] - date`.
2. Push to `main`. The workflow creates a draft release with the CHANGELOG section for that version as the notes.
3. Under **Releases**, review the draft and press **Publish release**, or delete it. A deleted draft is rebuilt by the next push (or manual run) of the same version.

The in-app updater only sees published releases, so a draft is never offered to users.

## Installing (for users)

Download the `.dmg` from the Releases page, open it, and drag TurtleSonic to Applications.

Without signing secrets (the default), the build is only ad-hoc signed, so macOS blocks the first launch: right-click the app → **Open** → **Open**, or run:

```bash
xattr -dr com.apple.quarantine /Applications/TurtleSonic.app
```

Also, each ad-hoc build has a new code identity, so macOS may ask again for the **System Audio Recording** permission after every update. Developer ID signing (below) avoids both problems.

## In-app updates

**About → Check for Updates** reads the repository's latest release from GitHub and, on request, installs it. Which repository is set by the `TurtleSonicGitHubRepository` key (`owner/name`) in `Config/TurtleSonic-Info.plist`; while it is empty the buttons stay disabled.

What a release must look like for the updater to use it (the workflow above already produces this):

- The repository is **public** (the check uses GitHub's unauthenticated API; a private repo answers 404).
- It is tagged `v<version>` with a plain numeric version such as `v0.7.0`. Tags like `v0.7.0-beta` are not understood.
- It has a `.dmg` asset (preferably `TurtleSonic-<version>.dmg`) containing `TurtleSonic.app`, whose bundle identifier matches and whose version number equals the tag. It must also have a valid code signature.

Updating replaces the app in place after it quits, then relaunches it. That needs the app's folder to be writable by the user; a copy running from Xcode's build folder, or from a folder the user can't write to, is not replaced. In that case the verified new app is shown in Finder to drag into Applications. With ad-hoc signed builds, macOS may ask again for the **System Audio Recording** permission after an update (see above). If a build is signed with a Developer ID, updates are only accepted from the same signing team.

## Optional: signed + notarized releases

Needs a paid Apple Developer Program membership. Add these under **Settings → Secrets and variables → Actions**. When all are present the workflow signs with Developer ID, enables hardened runtime, notarizes, and staples the DMG automatically:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERT_P12` | Base64 of your exported "Developer ID Application" certificate (`base64 -i cert.p12 \| pbcopy`) |
| `DEVELOPER_ID_CERT_PASSWORD` | Password you set when exporting the `.p12` |
| `APPLE_TEAM_ID` | 10-character team ID from developer.apple.com |
| `NOTARY_APPLE_ID` | Apple ID email used for notarization |
| `NOTARY_PASSWORD` | App-specific password from appleid.apple.com |

## Notes

- The workflow uses the `macos-26` runner and the newest installed Xcode. The project targets macOS 26.5, so if a run fails on the SDK or the test launch, check which Xcode and macOS versions the [runner image](https://github.com/actions/runner-images) currently ships.
- To skip the tests, delete the "Run tests" step.
