# Mac App Store release

The Xcode project builds the sandboxed Mac App Store app. `make install` builds the separate local distribution. Do not upload that ad-hoc build. The releases use the same bundle identifier; test the Store build on a separate Mac or macOS user rather than installing it over a working monitor. The Store build does not silently import private profiles from the local build.

## Build and test without an Apple account

Use full Xcode with a current macOS SDK. Run these commands from the repository root:

```sh
make test
make store-check
```

`store-check` archives the Release scheme for Apple silicon and Intel, checks the app, widget, helpers, license, icon catalog, and privacy manifests, and does not sign for distribution or contact App Store Connect. The [archive workflow](../.github/workflows/mac-app-store.yml) runs this on a hosted Mac. An unsigned archive is not a submission or a substitute for testing a provisioned build.

## Configure the Apple team

1. Use an active Apple Developer Program membership. Sign in to Xcode with the account that can sign for that team. The Account Holder must accept any outstanding agreements in Apple's portals. Keep signing keys outside the repository.
2. Enable signing for `org.slurmmonitor.desktop`, `org.slurmmonitor.desktop.widget`, and `org.slurmmonitor.desktop.mcp`. Xcode uses automatic signing. All three use the same team-prefixed [macOS App Group](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups). The SSH prompt helper inherits the host sandbox and has no group of its own.
3. In [App Store Connect](https://appstoreconnect.apple.com/apps), create a **macOS** app record for the host identifier. Use **Slurm Monitor**, primary language **English (U.S.)**, and SKU **slurm-monitor-macos** if available. Select the app's support and privacy URLs from the [listing](../fastlane/Deliverfile). Only Apple can confirm identifier and name availability.
4. Supply the real review contact, availability, pricing, age-rating answers, and applicable trader status. The source license is MIT; this project does not accept legal agreements or make export declarations on a publisher's behalf. The app uses SSH provided by macOS. Review [Apple's encryption questions](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation/) for the actual build, even though it bundles no cryptography library. Answer Apple's App Privacy questions against the [policy](../PRIVACY.md) and the actual code. The privacy manifest is not the questionnaire.

## Archive, upload, and submit

Set `TEAM_ID` in your shell. Set `BUILD_NUMBER` to a new positive integer for each upload. Xcode uses its signed-in account, or set **all three** of `ASC_KEY_PATH`, `ASC_KEY_ID`, and `ASC_ISSUER_ID` for a team App Store Connect API key. Do not paste the `.p8` contents into a shell command, issue, or chat. The API key authorizes Apple operations; it is not an app-signing identity.

```sh
make store-archive
make store-upload
```

`store-archive` creates `.build/store/SlurmMonitor.xcarchive`. `store-upload` validates that signed archive and uploads it through Xcode. Neither command submits it for review. Wait until Apple finishes processing the build. Test the provisioned app on a clean Mac: open the offline example; connect to a test cluster; verify the host fingerprint, cancel and retry SSH Login, refresh, add the widget, and query the MCP helper from an external client. Quit and verify the app-owned SSH session stops. Do not use private cluster data in review materials.

Install [fastlane](https://docs.fastlane.tools/getting-started/ios/setup/) to stage the prepared listing and screenshots. Use an Apple account with the App Manager role or the key settings above:

```sh
make store-listing
```

Check the screenshots, review notes, privacy policy, availability, and processed build in App Store Connect. Set `BUILD_NUMBER` to that **specific processed build**. The following command submits that build to Apple for review:

```sh
make store-submit
```

Submission is not publication. Release is manual after approval. See [Submit an app](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app/) for account permissions and status meanings.
