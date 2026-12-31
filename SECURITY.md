# Security

## Reporting a problem

Please do not open a public issue. Use **Security → Report a vulnerability** in this repository: only the maintainers see the report. Describe what an attacker can do and how to repeat it. Test only against a server of your own and never against accounts of other people.

Fixes go into the newest version.

## What is protected, and from whom

| Who | What they can do | What they cannot do |
| --- | --- | --- |
| Somebody with a copy of the database, or with full access to the server | See the address of a user, the names of the devices, which users share a list, how many entries there are, how large they are and when they change, how many files an entry has, how large these are and when it does not need them any more. Hide changes from the devices, or delete everything on the server | Read an entry or learn whether it is a task or a list. Open a file or learn its name or kind. Change an entry, exchange two of them, or give a device an older version of one that it has already seen. The devices notice it and send their version again |
| Somebody who has taken over the server or its address | Everything in the row above, and get the sign-ins of the devices that talk to it | Lead the apps to another server, or give them another program: both need the signature of a key that is not on any server. An app of a user with a server of their own only asks whether to go to the new address |
| Somebody with that key | Lead the apps to a server of theirs and see there what the row about full access says. Offer the users of Windows another program | Read a task with a server alone. Reach an app that comes from a store |
| Somebody in the same network | See that you use Asterleo | Read or change what is sent, as long as the address starts with `https://`. Without it the apps talk only to a server in your own network or VPN |
| Another user of the same server | Nothing | Reach the entries, devices or keys of others |
| Somebody with the link to a shared list | Read this list, with the names of its files, and join it with an account, until the owner switches the link off or makes a new one | Change anything or open a file without joining. Reach other lists, or see who the members are beyond the names they have chosen |
| A member of a shared list | Read and change everything in this list, and pass the link on | See the address, My Day, stars, reminders or other lists of the members. Remove members or delete the list for the others |
| Somebody who has been removed from a list | Keep what they have already seen | Read anything new, even with a copy of the database: the list has a new key, sealed for each remaining member. Get a file from the server any more |
| Somebody who guesses passwords | 10 attempts in 15 minutes from one address, and 100 in an hour from all of them | Get round this with a forged address or with many attempts at once |
| A page on the internet | Open a `asterleo://` link: show a list, a task, a new empty one or the question whether to join a list | Run anything, read anything or finish a sign-in that you have not started |
| Claude or ChatGPT, after you have allowed it on your computer | Read, add and change tasks in the lists that you have not hidden | Delete a task or a list, see hidden lists, or get the key |

## What is not protected

- **An unlocked device.** Whoever uses it as you sees your tasks. The key lies in the Keychain (and through iCloud Keychain on your other Apple devices), the Android Keystore, the Windows Credential Manager or a browser key that cannot be exported. The tasks themselves lie on the disk of a computer without encryption of their own: turn on BitLocker or FileVault.
- **Files that you have opened.** The installed apps keep them for the next time, up to 300 MB on a phone and 500 MB on a computer, and hand them to the program that shows them: in the folder of the app on a phone, and without encryption of their own on the disk of a computer. Asterleo does not look for viruses in files, not even in those that others add to a shared list; it cannot, because it does not see them on the server. Windows marks them as coming from the internet.
- **Somebody who has been removed from a list knows the keys of the files that were in it.** The server does not give them these files any more, but with a copy of its data they could open them.
- **Deleted files stay on the server for 30 days**, encrypted, so that a task that comes back has them.
- **The recovery code.** Whoever has it and can sign in to your account can read everything.
- **The members of a shared list trust each other.** Each of them can change or delete every task in it and write under any name. The history of a list is not kept.
- **Apple and Google learn when something happens in your shared lists.** Only they can wake up a phone whose app is closed. The app of the member who adds, completes or assigns a task tells the server that there is something to report, and the server sends an empty message to the phones of the others. The name of the list, the task and the member never leave the devices in a readable form. A server that is not set up for this sends nothing, and **Shared list activity** in the settings of the app turns it off.
- **A link to a shared list is a key.** It stays in the messenger or the mail through which you have sent it. Switch it off when everybody has joined.
- **The web version trusts the site that it comes from.** Whoever controls that site could replace the program itself. The public service therefore keeps it on a different site than the data. The installed programs do not have this weakness.
- **The one who makes the program could change it.** That is so with every program. What the apps get from outside is limited: Windows installs only a newer version with a valid signature and checksum, the stores have checks of their own, and no app takes code or rules for the encryption from a server.
- **What you hand over yourself.** Tasks that Claude or ChatGPT reads go to Anthropic or OpenAI. The backup that `import_ms_todo.py` saves is not encrypted.
- **Text in tasks can try to mislead an assistant.** The connector tells it to treat titles and notes as data, but no such rule is certain. It therefore has no tool for deleting.

## How this is checked

`server/tests/test_security.py` and `cloud/test/test_cloud.py` attack the servers: guessing, forged addresses, oversized and broken requests, rows of others. `tests/rules.json` makes sure that no app accepts a foreign, changed or older entry, or an address or a version without the right signature. `web/tests/walk.ts` tries to run a script in the page and to send something out of it. The encryption is described in [server/tools/asterleo.py](server/tools/asterleo.py), the web version in [web/README.md](web/README.md).

The versions of all libraries and build steps are fixed by checksum, and Dependabot proposes updates. Every release has a file `SHA256SUMS`. Nobody from outside has reviewed the program yet.
