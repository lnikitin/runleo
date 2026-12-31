# Asterleo

A to-do list in the spirit of Microsoft To Do with end-to-end encryption. It consists of a server (Docker), your own or a public one, and apps for Windows, Mac, Android, iPhone and the browser. The apps work offline and sync their changes once a connection is available. The interface is available in Russian, English and Uzbek: it follows the system language by default, and you can change it in the settings.

It has My Day with suggestions, Important, Planned, All and Completed views, lists and groups, steps, notes with headings, lists and links, files, categories, due dates, reminders, recurring tasks, sorting, search, work with several tasks at once, a dark theme, and a theme for every list and view: colors, light shades and pictures (drawn by `design/themes/draw.py`). You can share a list with other people by sending them a link. There is no Outlook integration.

**Encryption.** The apps encrypt everything you write before they send it, and the server has no key: whoever gets into the server or finds a copy of its database cannot read a single task, not even its date or whether it is done. The first device of an account makes the key and shows a recovery code. Another device gets the key by scanning the QR code or by typing that code. **Keep the code in a safe place: if you lose all your devices and the code, nobody can bring your tasks back.** The server still knows the names and addresses of the users, the names of their devices, how many entries they have, how large they are and when they change, and how many files belong to an entry and how large they are. The details are in [server/tools/asterleo.py](server/tools/asterleo.py), and [SECURITY.md](SECURITY.md) says what is protected from whom and what is not.

**Shared lists.** The owner of a list makes a link or a QR code. Whoever opens it sees the list, even without an account; whoever signs in and joins can also change it, up to 50 people per list. Tasks, steps, notes and due dates are shared, while My Day, stars, reminders and themes stay everybody's own. A task can be assigned to a member, in its details or by typing `@` and a name in a new task; what is assigned to you is also in the view **Assigned to me**, and a completed task shows who has done it. A shared list has a key of its own. It is in the part of the link that browsers do not send, so the server never gets it. Whoever adds or completes a task or assigns one is announced to the others as a notification; **Shared list activity** in the settings turns this off on a device. When the owner removes somebody, the list gets a new key, which the others receive by themselves. The owner can also switch the link off and keep the members. Links open in the web version: set `ASTERLEO_WEB_URL` on your server if the web version has an address of its own. Without a web version the link starts with `asterleo://` and opens only in the apps.

**Files.** A task can have files and photos, up to 50 MB in one task and 250 MB for each user; whoever runs a server can choose other limits. They are encrypted like everything else, and the server learns neither their names nor what they are. A file is sent in parts, so an upload that breaks off goes on where it was, and other devices load it when somebody opens it. In a shared list a file counts for the one who has added it, and only members can open it. When you delete a file or its task, the space is free at once, and the server erases the file 30 days later: until then, a task that you bring back brings its files back.

## 1. Server

You need a computer, NAS or VPS with Docker.

```bash
git clone https://github.com/lnikitin/runleo && cd runleo
cp .env.example .env    # enter a username and a password (at least 8 characters), or set up Google, Microsoft or Apple sign-in below
docker compose up -d --build
```

The server listens on port 8080. To check it, open `http://ADDRESS:8080/api/health`.

**Access away from home.** The simplest and safest option is to install [Tailscale](https://tailscale.com) on the server, the computer and the phone, and to use the server's Tailscale address in the apps. If you need access from the open internet, point a domain at the server, set it as `ASTERLEO_DOMAIN`, set `ASTERLEO_PORT=127.0.0.1:8080` and run `docker compose --profile https up -d --build`: Caddy obtains the certificate by itself. Without the `127.0.0.1:` part, port 8080 is open to the internet without encryption; `ufw` does not close it, because Docker bypasses that firewall. The apps refuse to send a password to such an address: without `https://` they talk only to a server in your own network or VPN.

**Behind a proxy of your own.** The server believes a proxy in a private network about the address of a visitor, because the limits for wrong passwords depend on it. If yours has a public address, set `FORWARDED_ALLOW_IPS` in `.env` to that address.

**In the browser.** With HTTPS the server also shows the web version at `https://YOUR_DOMAIN/app/`. How it protects the tasks is described in [web/README.md](web/README.md).

**Backup.** The server makes a copy of the database every day and keeps the last 7 in `data/backups`. `docker compose exec asterleo asterleo copy /data/backups/now.db` makes one at once. They are on the same disk, so also copy that folder somewhere else, or turn on backups at your hosting provider. The files that belong to tasks are not in these copies but in `data/files`: copy that folder as well. To restore, stop the server, replace `data/asterleo.db` with a copy, delete `data/asterleo.db-wal` and `data/asterleo.db-shm`, and start the server again. The apps notice it and bring back by themselves what is newer than the copy.

**Moving to another address.** Take the folder `data` to the new server and start it there. Then set `ASTERLEO_MOVED=https://NEW_ADDRESS` in the `.env` of the old one, without its data if you like, and let it run for some months. The apps show that the server has moved and ask whether to use the new address; nobody has to sign in again, and what they have not sent yet arrives there. If you move only the machine and keep the domain, the apps notice nothing at all, so a domain of your own is the best preparation. In the browser the new address is a new site: there everybody signs in again and enters the recovery code, and links to shared lists have to be sent anew if they led to the old site.

**Users.** The password in `.env` is used only when the user is first created. After that:

```bash
docker compose exec asterleo asterleo list
docker compose exec asterleo asterleo adduser anna
docker compose exec asterleo asterleo passwd lev
docker compose exec asterleo asterleo disable anna    # signs out everywhere, keeps the tasks
```

### Sign-in with Google, Microsoft or Apple

Users are created automatically at their first sign-in, provided that their address is allowed. You need a domain with HTTPS (see above). Set up the providers you need.

**Who may sign in.** List company domains and single addresses in `ASTERLEO_ALLOWED`, for example `company.com, friend@gmail.com`. A domain lets in only accounts that the organization itself manages in Google Workspace or Microsoft Entra; a personal account with a company address has to be listed as a single address. To let anyone register, see [Public service](#public-service).

**Google**

1. In the [Google Cloud console](https://console.cloud.google.com/auth/overview), create a project and fill in the app name and contact address. For the audience, choose **Internal** if everyone is in your Google Workspace, otherwise **External**, and then publish the app.
2. Under **Clients**, create a client of type **Web application** with the redirect URI `https://YOUR_DOMAIN/api/oauth/callback/google`.
3. Put the client ID and the secret into `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`.

**Microsoft**

1. In the [Microsoft Entra admin center](https://entra.microsoft.com), open **App registrations** and create a registration. For a company, choose accounts in this organization only. Set a redirect URI of type **Web**: `https://YOUR_DOMAIN/api/oauth/callback/microsoft`.
2. Put the application (client) ID into `MICROSOFT_CLIENT_ID` and the directory (tenant) ID into `MICROSOFT_TENANT`. For personal accounts only, use `consumers` instead of the tenant ID.
3. Under **Certificates & secrets**, create a client secret and put its value into `MICROSOFT_CLIENT_SECRET`. The secret expires: note the date and replace it in time, otherwise Microsoft sign-in stops working.

**Apple.** The iPhone app must offer it next to Google sign-in, otherwise Apple does not accept the app. You need a membership in the [Apple Developer Program](https://developer.apple.com/programs/).

1. Under [Identifiers](https://developer.apple.com/account/resources/identifiers/list), create an App ID with the bundle ID `io.github.lnikitin.asterleo` and turn on **Sign in with Apple** and **App Groups**.
2. Under **Keys**, create a key with **Sign in with Apple** for this App ID and download the `.p8` file. Apple lets you download it only once.
3. Put the team ID into `APPLE_TEAM_ID`, the key ID into `APPLE_KEY_ID` and the content of the file into `APPLE_PRIVATE_KEY`, in one line: `grep -v -- ----- AuthKey_XXXX.p8 | tr -d '\n'`.
4. To show the button on Windows and Android too, create a **Services ID** with the return URL `https://YOUR_DOMAIN/api/oauth/callback/apple` and put it into `APPLE_SERVICE_ID`.

A person who hides their address from Apple gets a random one, so with a list in `ASTERLEO_ALLOWED` they are not let in.

Then run `docker compose --profile https up -d --build`. If something is missing, the reason is in `docker compose logs asterleo`; refused sign-ins are logged there too.

**Existing users.** To let a user with a password sign in with Google or Microsoft and keep their tasks, give them an address **before** their first such sign-in:

```bash
docker compose exec asterleo asterleo email lev lev@company.com
```

**When someone leaves**, run `disable`. Blocking their Google or Microsoft account prevents new sign-ins, but devices that are already signed in keep working until then.

### Public service

There are two ways to run it. This server with one database is enough for a few thousand people. For more, or to pay nothing at the start and have no machine to look after, use [the server for Cloudflare](cloud/README.md): it answers the same requests, keeps every account in a small database of its own near its owner and grows by itself.

With these settings, anyone can register with a Google, Microsoft or Apple account:

```
ASTERLEO_ALLOWED=*
MICROSOFT_TENANT=common
ASTERLEO_OPERATOR=Your name or company
ASTERLEO_CONTACT=support@YOUR_DOMAIN
```

The server then shows a home page, a privacy policy (`/privacy`) and terms of service (`/terms`) at your domain. The texts are in `server/pages` and describe what the program does. **Read them before launch and have a lawyer check them**: you are the one responsible for people's data.

1. **Google.** Choose the **External** audience and publish the app. On the **Branding** page, enter the addresses of the home page, the privacy policy and the terms, confirm that you own the domain, and submit the app for brand verification.
2. **Microsoft.** When registering the app, choose accounts in any organization and personal Microsoft accounts. On **Branding & properties**, enter the same addresses. Some organizations let their employees sign in only after an administrator approves the app.
3. **Apps.** In the GitHub repository, open Settings → Secrets and variables → Actions → **Variables** and add `ASTERLEO_SERVER` with the value `https://YOUR_DOMAIN`. The next build opens with the Google and Microsoft buttons and does not ask for a server address.
4. **Signing key.** Create it before you give out the APK (see [Development](#development)).
5. **Keys for the day when something changes.** Make them before the first release, because an app only believes the keys that it was built with (see [New addresses, versions and protocols](#new-addresses-versions-and-protocols)).

Each user may have up to 100,000 entries (`ASTERLEO_MAX_ITEMS`; lists, tasks, steps and marks of deleted ones) and 100 MB (`ASTERLEO_MAX_MB`), and besides 250 MB of files (`ASTERLEO_MAX_FILES_MB`; 0 switches files off) with up to 50 MB in one task (`ASTERLEO_MAX_FILE_MB`). `asterleo storage NAME 1000` gives one user more room. Users can delete their account in the app settings. Accounts that use the same address through Google and Microsoft are joined only when the provider runs that mailbox; otherwise they stay separate, for safety.

```bash
docker compose exec asterleo asterleo stats
docker compose exec asterleo asterleo disable NAME    # block an abuser
docker compose exec asterleo asterleo delete NAME     # delete on request
```

## 2. Apps

Released versions are in the [Releases](https://github.com/lnikitin/runleo/releases) section: `Asterleo-Setup.exe` and `Asterleo.apk`. Until the first release is published, download the files from the bottom of the latest successful run page under [Actions](https://github.com/lnikitin/runleo/actions) (you must be signed in to GitHub). On first launch, enter the server address (for example `todo.example.com` or `http://192.168.1.10:8080`; HTTPS is used if you omit `http://`) and choose how to sign in: Google, Microsoft or a password. Google and Microsoft open in the browser, and the app never sees that password.

Every app is written for its system and nothing else runs underneath, so they open at once and need little: on Windows and on the Mac about 40 and 30 MB of memory.

The files are not signed with a publisher certificate, so Windows SmartScreen and Android will show a warning.

**iPhone and Mac.** The apps need iOS 26 and macOS 26 or later. Apple allows installing apps on an iPhone only through the App Store or TestFlight; how to put it there is in [store/ios.md](store/ios.md).

**Browser.** The web version can be installed from the menu of the browser and works without a connection, see [web/README.md](web/README.md).

**Sync.** An app that is open sends every change at once, and the other open devices show it almost at once. Without a connection everything keeps working, and the changes are sent as soon as the connection is back. If two devices change different fields of the same task, both changes stay; notes are joined line by line. The devices do this themselves, because the server cannot read the tasks.

**Reminders.** On Android the system shows them even when the app is closed. A reminder created on another device reaches the phone through background sync, roughly every 15 minutes, or less often when battery saving is on. Some phones require you to turn off battery optimization for Asterleo. On Windows and on the Mac the system shows them too, even after you have closed the app; only a reminder that you set on another device needs the app to be running or to have been opened since. On Windows you can let it start together with the system: it then stays near the clock. On iPhone the system shows them even when the app is closed, but iOS itself decides how often the app may sync in the background, so a reminder set on another device can arrive late if you have not opened Asterleo for a while.

**Notifications about shared lists.** A running app shows them at once: on Windows and on the Mac also without a window, in the browser while a page with Asterleo is open. An Android phone finds the changes with the background sync, an iPhone when iOS lets it. The public server can also wake phones up at once through Google and Apple, which learn nothing from it but the moment, see [cloud/README.md](cloud/README.md#notifications-about-shared-lists). The own server cannot do this.

## 3. Moving from Microsoft To Do

**In the app**, open Settings → Import from Microsoft To Do and sign in to your Microsoft account. The app copies lists, tasks (completed ones included), steps, notes with their formatting and links, attached files, categories, due dates, reminders, importance and recurrence. It gets them directly from Microsoft and encrypts them: neither the tasks nor the permission to read them pass through the Asterleo server. Nothing changes in To Do.

You can repeat the import, for example if you use both apps for a while. There are no duplicates, and what you have changed in Asterleo stays. Groups of lists, My Day and themes are not available from Microsoft. If there is no room for all files, the app shows the tasks whose files have stayed in To Do.

**On the server**, the administrator turns the import on once:

1. In the [Microsoft Entra admin center](https://entra.microsoft.com), open the app registration that you use for sign-in, or create one that allows any organization and personal Microsoft accounts.
2. Under **Authentication**, add the platform **Mobile and desktop applications** with the custom redirect URI `asterleo://import`.
3. Under **API permissions**, add the delegated Microsoft Graph permission `Tasks.Read`.
4. For the web version, add the platform **Single-page application** with its address, for example `https://YOUR_DOMAIN/app/`.
5. If you do not offer sign-in with Microsoft, put the application (client) ID into `MICROSOFT_IMPORT_CLIENT_ID` and run `docker compose up -d`. Otherwise nothing else is needed.

Some organizations let their employees use an app only after an administrator approves it.

**Without the app**, use the script `server/tools/import_ms_todo.py`. It does not copy attached files. It needs no app registration and also saves a full copy of your To Do data to `ms-todo-backup.json`. Run it on your own computer and not on the server: it asks for your recovery code and encrypts the tasks before it sends them.

1. Open [Graph Explorer](https://developer.microsoft.com/graph/graph-explorer) and sign in to your Microsoft account.
2. Run the query `GET https://graph.microsoft.com/v1.0/me/todo/lists`. If permissions are missing, grant `Tasks.Read` on the **Modify permissions** tab.
3. Copy the token from the **Access token** tab. It is valid for about an hour; do not show it to anyone.
4. Run the script and paste the token (the file `asterleo.py` from the same folder has to be next to it):

```bash
pip install cryptography
python import_ms_todo.py --token --server http://192.168.1.10:8080 --user lev
```

On Windows, run `pip install tzdata` first if you use `--timezone`.

## 4. Claude and ChatGPT

The apps for Windows and the Mac can let Claude or ChatGPT on the same computer work with your tasks: "what is due this week", "add steps to the presentation", "move everything about the trip to Friday". It is off until you turn it on.

1. In Asterleo open Settings → **Claude, ChatGPT** and turn the connection on. Below, choose the lists that they may see; they learn nothing about the others.
2. **Claude:** press **Add to Claude** and confirm the installation in the window that Claude opens.
3. **ChatGPT and other programs** that support MCP servers on the computer: press **Copy the command** and paste it where the program asks for the command of an MCP server.

The connector is the app itself, started a second time without a window, so the key never leaves your computer and the server learns nothing. But what the assistant reads, it reads: those tasks go to Anthropic or OpenAI as a part of your conversation. It can read, add and change tasks and add lists. It cannot delete anything.

## New addresses, versions and protocols

This is for whoever runs a public service. The apps are prepared for three changes, and each of them is safe even if somebody has taken over the server.

**Two keys.** Everything below is believed only with a signature. On a computer of your own, run

```bash
pip install cryptography
python server/tools/sign.py key first.key
python server/tools/sign.py key second.key
```

and put the two public halves that it shows into `keys` in `design/service.json`. The next builds of all apps know them. Keep the files and their passwords in two different places, for example in a password manager and on a stick in a drawer, and never on the server, on GitHub or in a chat. With a stolen key somebody could lead the apps to another server, which would get their sign-ins and their encrypted entries but still could not read a task, or offer another program to the users of Windows, which could. If a key is lost, use the other one and add a new one with the next version. As long as `keys` is empty, the apps ignore all of this.

**Another address.** Keep your own domain and point it at the new server: then nothing has to be announced. Only if the domain itself is lost or blocked, sign where the server is now:

```bash
python server/tools/sign.py moved first.key --number 1 --from https://api.old.example --to https://api.new.example > moved.txt
```

The number goes up with every move. Put the line into `ASTERLEO_MOVED` on the old server if it still answers, into `moved` in `design/service.json` for the next versions, and on a page whose address is in `places` in the same file, for example in a public repository. An app that does not reach its server looks there at most once an hour, checks the signature and goes over by itself, with its key and everything that it has not sent yet. The list of places is a part of the apps, so fill it before the first release. The web version learns the new address with its next version: publish it with the new `ASTERLEO_SERVER` at the same address as before, because the browser keeps the key only for that address.

**A new version.** The iPhone and Android update apps by themselves, and so does the web version. The program for Windows asks once a day whether there is a new one, and shows it at the bottom of the list. After a release has been published, sign its installer and attach the file `windows.txt` to the same release:

```bash
python server/tools/sign.py update first.key --version 1.4.0 --address https://github.com/lnikitin/runleo/releases/download/v1.4.0/Asterleo-Setup.exe Asterleo-Setup.exe > windows.txt
```

The program installs only a newer version, and only the very file that you have signed. An app never gets new code or other instructions for the encryption from a server.

**Another protocol.** The apps and the server name the version of the way they talk; at the moment there is only 3. A new version is added beside the old one, so that nobody has to update on the same day. When nearly everybody has a newer app, give the old one an end, for example `ASTERLEO_PROTOCOL_ENDS=3=2030-12-31`: the old apps show it from 60 days before, and after that day they ask for an update and keep the changes until then. What only a newer app can read is left alone by the old ones: they say that there is something, never write over it and never delete it.

## Development

| Folder | |
| --- | --- |
| `server`, `cloud` | tools, tests and the image of the own server, and the public one ([Cloudflare](cloud/README.md)) |
| `rust` | the own server (`rust/server`: Rust, SQLite), the core (`rust/core`) and the app for Windows (`rust/windows`: Rust, [Slint](https://slint.dev)) |
| `ios` | the apps for iPhone and Mac (Swift, SwiftUI) |
| `android` | the app for Android (Kotlin, Compose) |
| `web` | the [web version](web/README.md) (TypeScript, Preact) |
| `site` | the [landing page](site/README.md) |
| `design` | what all apps share: texts and pictures |
| `tests` | the rules that every app has to follow |

Interface texts are in `design/texts.json`: the English text is the key, followed by its Russian and Uzbek translations. Texts of a single app are in its `tools` folder. After changing one, run `ios/tools/strings.py`, `android/tools/strings.py`, `rust/windows/tools/strings.py` and `web/tools/shared.py`; the builds check that nothing is missing.

**The own server** is one program without anything around it. Without Docker: `cd rust && cargo run --profile server -p asterleo-server`; it listens on port 8080 and keeps its data in the folder `data`. `asterleo-server help` shows the commands. Its tests start the real program:

```bash
cd rust && cargo build --profile server -p asterleo-server --bins --examples && cargo test -p asterleo-server
pip install -r ../server/tests/requirements.txt && cd ../server && python -m pytest tests
```

**Sync and encryption.** `rust/server/src/sync.rs` describes the requests: the server keeps encrypted rows and only makes sure that nobody overwrites a version they have not seen. `server/tools/asterleo.py` has everything that a device does: the keys, the encryption and the rules for joining changes. The apps have the same rules in their own languages. `server/tests/test_model.py` tries them out on random histories in which requests get lost, clocks are wrong, apps crash and the server is restored from a copy; for thousands of them, run `ASTERLEO_TEST_RUNS=10000 python -m pytest tests/test_model.py` in `server`. `tests/rules.json` and `tests/histories.json` check that the apps follow the same rules, down to the encrypted bytes. After changing a rule, change it everywhere and run `python server/tests/make_rules.py` and `python server/tests/make_histories.py`. `server/tests/chaos.py` is a server behind a bad connection for the tests of the apps.

The Android app in `android` is written in Kotlin with Jetpack Compose and Material 3. Open the folder in Android Studio, or run `gradle assembleRelease` there. The `android` workflow builds the app and walks through it on emulators with Android 10, 16 and 17; `android/uitest` holds that test. The font is Google Sans (SIL Open Font License, see `android/app/src/main/assets/GoogleSans-OFL.txt`).

The apps for iPhone and Mac in `ios` are written in Swift; `ios/Core` holds the data, the sync and the rules and also builds on Linux. On a Mac with Xcode, run `brew install xcodegen && cd ios && xcodegen` and open `Asterleo.xcodeproj`. The `ios` workflow builds the apps and walks through them in a simulator and on a Mac.

The app for Windows in `rust` needs no Visual Studio project: `cargo build --release -p asterleo` makes `Asterleo.exe`. `cargo test -p asterleo` walks through its screens on any system and draws them into the folder `ASTERLEO_SHOTS`; the `windows` workflow also tries out the finished program and the installer on Windows.

Every push to `main` runs the tests and builds the apps for Windows and Android; the files are at the bottom of the run page under Actions. To publish a version, create a release on GitHub with a new tag such as `v1.0.1`: in about 10 minutes the build attaches the installers to it.

To install a new APK over the old one, you need a permanent signing key. Create it once, on any computer with Docker, for example on the server:

```bash
docker run --rm -it -v "$PWD:/key" -w /key eclipse-temurin:21 \
  keytool -genkeypair -keystore asterleo.jks -alias asterleo -keyalg RSA -keysize 4096 -validity 10000
base64 -w0 asterleo.jks
```

Then, in the repository settings (Settings → Secrets and variables → Actions), add `ANDROID_KEYSTORE_BASE64` with the output of the second command and `ANDROID_KEYSTORE_PASSWORD` with the password you chose. Keep `asterleo.jks` and the password in a password manager and delete the file from the server. Without the key you have to uninstall the app before updating; your data stays on the server.

Everything for Google Play is in [store](store/README.md).
