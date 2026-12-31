# Publishing on Google Play

The texts and pictures for the store page are in `en-US` and `ru-RU`, the icon is `icon.png` (all icons are made by `design/icon.py`). The pictures of the app are taken by `test8Store` in `android/uitest`. This page holds the answers for the Play Console. They describe the program as it is now: check them again whenever you change what it collects.

## Before the first upload

1. **Decide on the application ID.** It is `io.github.lnikitin.asterleo` and can never be changed after the first upload. If you would rather use your own domain, change it now.
2. **Launch the public server** (see the main README) and add the `ASTERLEO_SERVER` variable, otherwise the app asks for a server address.
3. **Create the signing key** and add both secrets (see the main README). Google Play calls it the upload key; let Google manage the app signing key itself. APKs from the Releases page are then signed with a different key than the ones from Google Play, so a user cannot switch between the two without reinstalling.
4. Take `Asterleo-GooglePlay.aab` from the `android` archive of the latest build under Actions.

## App content

| Section | Answer |
| --- | --- |
| Privacy policy | `https://YOUR_DOMAIN/privacy` |
| Ads | No ads |
| App access | Access is restricted. Create a user for reviewers with `docker compose exec asterleo asterleo adduser google-review`, then enter the username, the password and this instruction: "On the first screen tap Sign in with a password, then enter the recovery code." Sign in with this user yourself first and add the recovery code that the app shows |
| Target audience | 13 and over is the simplest choice: an app for younger children has to meet extra rules |
| Content rating | Category "Utility, Productivity, Communication, or Other"; users can share lists with people to whom they send a link, so answer "yes" to the question about sharing content between users |
| Government, financial and health features | None |
| Category | Productivity |

## Data safety

Does the app collect or share user data: **yes, it collects; it does not share**. Encrypted in transit: **yes**. Users can request deletion: **yes**, at `https://YOUR_DOMAIN/delete-account`. Account creation: **OAuth**, and also username and password for users created by the administrator.

| Data type | Collected | Required | Purpose |
| --- | --- | --- | --- |
| Personal info: email address | Yes | Yes | App functionality, account management |
| Personal info: user IDs | Yes | Yes | App functionality, account management |
| Device or other IDs: the address that Google gives the app for notifications | Yes | No, only for notifications about shared lists | App functionality |

Tasks, lists and notes are not in the table: they are end-to-end encrypted, and Google does not count data that only the user can read as collected. The form has no other place for this.

None of it is processed only temporarily. The app contains no advertising, analytics or crash reporting libraries. It contains Firebase Cloud Messaging for the notifications, which it starts only when the user has a shared list and the server offers them.

## Permissions

`SCHEDULE_EXACT_ALARM` is for reminders at the time the user has chosen. The user grants it in the system settings, and without it reminders still arrive, but possibly late. `USE_EXACT_ALARM` must not come back: Google Play allows it only for alarm clocks and calendars, and the build fails if it appears.

## Testing before release

A personal developer account created after 13 November 2023 needs a closed test with at least 12 people who stay in it for 14 days in a row. Invite a few more than 12, because one person leaving restarts the count. Ask them to use the app and write to you: Google asks what you learned from the test.
