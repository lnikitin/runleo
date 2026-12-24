# RunLeo

A to-do list in the spirit of Microsoft To Do that keeps its data on your own server. It consists of a server (Docker) and apps for Windows and Android. The apps work offline and sync their changes once a connection is available. The interface is available in Russian, English and Uzbek: it follows the system language by default, and you can change it in the settings or on the sign-in screen.

It has My Day with suggestions, Important, Planned, All and Completed views, lists and groups, steps, notes, due dates, reminders, recurring tasks, sorting, search, list colors and a dark theme. There are no shared lists, attachments or Outlook integration.

## 1. Server

You need a computer, NAS or VPS with Docker.

```bash
git clone https://github.com/lnikitin/runleo && cd runleo
cp .env.example .env    # enter a username and a password (at least 8 characters)
docker compose up -d --build
```

The server listens on port 8080. To check it, open `http://ADDRESS:8080/api/health`.

**Access away from home.** The simplest and safest option is to install [Tailscale](https://tailscale.com) on the server, the computer and the phone, and to use the server's Tailscale address in the apps. If you need access from the open internet, point a domain at the server, set it as `RUNLEO_DOMAIN` and run `docker compose --profile https up -d`: Caddy obtains the certificate by itself. Do not expose port 8080 to the internet directly: without HTTPS, your password and tasks travel in plain text.

**Backup.** Stop the server (`docker compose stop`), copy the `data` folder and start the server again.

**Users.** The password in `.env` is used only when the user is first created. After that:

```bash
docker compose exec runleo python -m app.manage passwd lev
docker compose exec runleo python -m app.manage adduser anna
```

## 2. Apps

Released versions are in the [Releases](https://github.com/lnikitin/runleo/releases) section: `RunLeo-Setup.exe` and `RunLeo.apk`. Until the first release is published, download the files from the bottom of the latest successful run page under [Actions](https://github.com/lnikitin/runleo/actions) (you must be signed in to GitHub). On first launch, enter the server address (for example `http://192.168.1.10:8080`; HTTPS is used if you omit `http://`), your username and your password.

The files are not signed with a publisher certificate, so Windows SmartScreen and Android will show a warning.

**Reminders.** On Android the system shows them even when the app is closed. A reminder created on another device reaches the phone through background sync, roughly every 15 minutes, or less often when battery saving is on. Some phones require you to turn off battery optimization for RunLeo. On Windows the app itself shows reminders, so it has to be running: the close button minimizes it to the notification area.

## 3. Moving from Microsoft To Do

The `server/tools/import_ms_todo.py` script runs on any computer with Python 3.10+ and changes nothing in To Do.

1. Open [Graph Explorer](https://developer.microsoft.com/graph/graph-explorer) and sign in to your Microsoft account.
2. Run the query `GET https://graph.microsoft.com/v1.0/me/todo/lists`. If permissions are missing, grant `Tasks.Read` on the **Modify permissions** tab.
3. Copy the token from the **Access token** tab. It is valid for about an hour; do not show it to anyone.
4. Run the script and paste the token:

```bash
python import_ms_todo.py --token --server http://192.168.1.10:8080 --user lev
```

On Windows, run `pip install tzdata` first if you use `--timezone`. Instead of a token you can use your own Microsoft Entra app: `--client-id ID`.

A full copy of the data is saved to `ms-todo-backup.json`. Running the script again creates no duplicates. It moves lists, tasks (completed ones included), steps, notes, due dates, reminders, importance and recurrence. The Microsoft API does not expose list groups, My Day or themes. The script skips attachments and lists the affected tasks at the end.

## Development

Interface texts are in `client/lib/i18n.dart`: the English string is the key, followed by its Russian and Uzbek translations. A test checks that no text is missing.

Every push to `main` runs the tests and builds both apps; the files are at the bottom of the run page under Actions. To publish a version, create a release on GitHub with a new tag such as `v1.0.1`: in about 10 minutes the build attaches the installers to it.

To install a new APK over the old one, you need a permanent signing key. Create it once and keep it in a safe place:

```bash
keytool -genkeypair -keystore runleo.jks -alias runleo -keyalg RSA -keysize 4096 -validity 10000
base64 -w0 runleo.jks
```

Then, in the repository settings (Settings → Secrets and variables → Actions), add `ANDROID_KEYSTORE_BASE64` with the output of the second command and `ANDROID_KEYSTORE_PASSWORD` with the password. Without the key you have to uninstall the app before updating; your data stays on the server.
