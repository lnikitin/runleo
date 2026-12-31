# Publishing on the App Store

You need a membership in the Apple Developer Program (99 US dollars a year). A Mac is not needed: GitHub Actions builds the app and sends it to Apple.

## Once

1. **Decide on the bundle ID.** It is `io.github.lnikitin.asterleo` and can never be changed after the first upload. If you would rather use your own domain, change it in `ios/project.yml`, `ios/Shared/Shared.swift`, `ios/App/AppModel.swift` and set `APPLE_BUNDLE_ID` on the server.
2. **Launch the public server** and set up Sign in with Apple on it (see the main README). Add the `ASTERLEO_SERVER` variable in the GitHub repository, otherwise the app asks for a server address.
3. In the [developer account](https://developer.apple.com/account/resources/identifiers/list), register the app group `group.io.github.lnikitin.asterleo` and the App IDs `io.github.lnikitin.asterleo` (Sign in with Apple, App Groups, Push Notifications), `io.github.lnikitin.asterleo.widgets`, `io.github.lnikitin.asterleo.share` and `io.github.lnikitin.asterleo.push` (App Groups). Choose the app group in all four. The server needs a key for the notifications, see [cloud/README.md](../cloud/README.md#notifications-about-shared-lists).
4. In [App Store Connect](https://appstoreconnect.apple.com), create the app with this bundle ID.
5. There, under Users and Access → Integrations → App Store Connect API, create a team key with the **Admin** role: only this role may create the signing certificate. In the GitHub repository (Settings → Secrets and variables → Actions), add the secrets `APPSTORE_PRIVATE_KEY` (the whole `.p8` file), `APPSTORE_KEY_ID` and `APPSTORE_ISSUER_ID`, and the variable `APPLE_TEAM_ID`.

## Every version

Raise `MARKETING_VERSION` in `ios/project.yml`. Then open Actions → ios → Run workflow, tick **Send to TestFlight** and start it. After the tests the build appears in TestFlight. Install it on your own iPhone first and check what a simulator cannot show: Sign in with Apple, reminders and news of a shared list on a locked phone, and sync in the background.

When the first version is in the App Store, put its links into `stores` in `design/service.json` (`ios` and `mac`). The next versions then open them when somebody needs an update; without a link the app only says so.

## App privacy

| Data type | Linked to the user | Tracking | Purpose |
| --- | --- | --- | --- |
| Contact info: email address | Yes | No | App functionality |
| Identifiers: device ID (the address that Apple gives the iPhone for notifications) | Yes | No | App functionality |

Tasks, lists and notes are end-to-end encrypted: nobody but the user can read them, so by Apple's definition they are not collected. The user's own photo for a theme stays on the iPhone and is not collected. The same answers are in `ios/App/PrivacyInfo.xcprivacy`.

## App review

- Category: Productivity. Privacy policy: `https://YOUR_DOMAIN/privacy`.
- Sign-in for the reviewer: create a user with `docker compose exec asterleo asterleo adduser apple-review`, enter the username and the password, and add this note: "On the first screen tap Sign in with a password, then enter the recovery code." Sign in with this user yourself first and add the recovery code that the app shows.
- Account deletion: Lists → Settings → Delete account.
- Export compliance: the app uses only the encryption that iOS provides (CryptoKit, HTTPS), so `ITSAppUsesNonExemptEncryption` is false.
- The store page can use the texts from `en-US` and `ru-RU`. App Store Connect has no Uzbek store page, but the app itself is in Uzbek too.
