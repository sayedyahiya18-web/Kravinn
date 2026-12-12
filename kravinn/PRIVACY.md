# Kravinn privacy notice

**Draft for review by a lawyer before publication.** It describes what the code
actually does today; it is not legal advice.

Last reviewed: 31 August 2026

## The short version

Kravinn reads your project on your own machine and shows it on your own phone.
Nothing about your project is sent to Kravinn's servers, because Kravinn has no
servers. The two apps talk directly over your local network, encrypted.

One thing does leave your device, and only one: signing in. Creating an account
sends your email address and password to Google Firebase, which is what checks
them. Nothing about your projects goes with it — not a file name, not a commit
message, not a line of code. Firebase holds your email address and the times it
was used to sign in, and that is the whole of it.

## What Kravinn reads

**From the project folder you select:**

- Source file paths, sizes, modification times and line counts
- File contents, to find imports, TODO comments and configuration values
- Dependency manifests (`package.json`, `pubspec.yaml` and equivalents)
- Configuration files (`tsconfig.json`, `analysis_options.yaml`, `Dockerfile`,
  CI workflows, `.gitignore`, `LICENSE`)
- The **names** of environment variables in `.env.example`. Values are never
  read or stored.

**From git, scoped to the selected folder:**

- Commit hashes, messages, dates and **author names**
- Branch name and which files each commit changed

Author names are personal data about people who may never have used Kravinn.
They are read from the local repository, stored only on your machine, and shown
only to devices you have paired.

**From your AI agents' own session transcripts:**

Kravinn reads the Claude Code transcripts in your home folder,
`~/.claude/projects/*/*.jsonl`. These are outside the project folder you
selected, and they are how Kravinn knows what your agents cost.

Two separate things are taken from them:

- **Usage figures**, for the Token Utilization tab: the number of tokens in each
  message, the model name, the timestamp, the working directory, and the file
  paths the agent's tool calls touched. The text of the conversation is not
  read for this.
- **The text of prompts you typed**, for the Memory section. A transcript marks
  a real typed prompt separately from replayed history, and Kravinn stores those
  prompts as the instructions you have given. **Your own words are stored and
  shown on your paired phone.** Values that look like credentials are scrubbed
  out first, but treat this as: what you type to an agent, Kravinn can show you
  later.

Both stay on your machine and go only to devices you have paired.

**From the operating system (Windows only):**

- Whether `code.exe`, `node.exe`, `dart.exe`, `flutter.exe` or `python.exe` are
  running, and if so their process ID and memory use.

Kravinn queries those five names specifically. It does not enumerate the other
processes on your machine. A tool that is not running is simply absent from the
list rather than reported as idle.

## What Kravinn never stores

Values that look like credentials — API keys, tokens, passwords, private keys,
connection strings with embedded passwords — are masked before anything is
written to disk or sent to a paired device. The setting's **name** is kept so
the record stays useful; the value is replaced with `[redacted]`.

If you find a secret that survived this, treat it as a bug and report it.

## Where data is stored

| What | Where |
|---|---|
| Decisions, memory, recorded decisions | `.kravinn/` inside the scanned project |
| Decisions Kravinn found, and any you recorded | `%APPDATA%\.kravinn\projects\` — never inside your project |
| Downloaded reports | your device's app storage |
| Pairing sessions | memory only, cleared when the desktop app closes |

`.kravinn/` lives inside your repository. If you commit it, its contents go
wherever your repository goes — including to any public host. Add `.kravinn/`
to `.gitignore` if you would rather keep it local.

## Writing into your project

**Kravinn does not write into your project. It only reads.**

Nothing is created, modified, moved or deleted inside a folder you select — not
your code, not a configuration file, not a folder of Kravinn's own. Your `git
status` is exactly as you left it.

What Kravinn works out about a project — the decisions it found, any you
recorded, the deployment record — is kept in its own settings directory,
`%APPDATA%\.kravinn\projects\`, in a folder named after a hash of the project's
path.

Two things it used to do and no longer does:

- It wrote a `.kravinn/` folder into every project it scanned. If you have one
  from an older version, Kravinn copies what it needs out of it on first read
  and then leaves it alone — it is your file to delete.
- It could write `AGENTS.md`, `CLAUDE.md`, `GEMINI.md` and `.cursor/rules/` so
  coding agents would read your decisions. That feature is removed, along with
  the switch that turned it on.

## Third-party AI agents

Kravinn reads the session logs your AI coding agents write, and it does not
write anything for them to read. What those tools do with your code is governed
by **their** terms, not Kravinn's, and Kravinn neither controls nor monitors it.

Kravinn itself contains no AI or LLM integration. Every decision it reports is
derived deterministically from files, git history and manifests.

## Network behaviour

The desktop app listens on port 8080 on all network interfaces so your phone can
reach it. Access requires the pairing code shown on screen; a device that
presents the wrong code is refused, and repeated failures lock pairing for five
minutes. Sessions expire after 30 minutes of inactivity, are revoked when the
code rotates, and are tied to the device they were issued to — a session token
copied to another device is refused.

No cross-origin browser access is permitted.

Anyone on the same network can see that port 8080 is open. They cannot read
anything through it: the connection is TLS, and the desktop's certificate
fingerprint travels inside the QR code so your phone will talk to that desktop
and refuse any other. Traffic on the network cannot be read or impersonated.

A correct pairing code is not enough on its own. It puts the device in a queue,
and somebody at the desktop has to approve it — both screens show the same
confirmation number so the right request is the one approved. Approved devices
are listed on the desktop and can be revoked there.

**No fonts, analytics, crash reports or telemetry of any kind are fetched or
sent.** Earlier versions fetched fonts from Google at runtime; the fonts are now
bundled inside the app, runtime fetching is switched off, and a test fails the
build if either changes. See `THIRD_PARTY_NOTICES.md` for the font licences.

## Signing in

Authentication is handled by Google Firebase Authentication. When you register
or sign in, your email address and password are sent to Google over an
encrypted connection; Google stores the address and a hash of the password, and
records when you sign in.

- Your password is never stored by Kravinn, in either app.
- Firebase is never given anything about a project. In the code, exactly one
  file is allowed to reference it, and automated tests fail the build if a
  second one does or if account identity is ever attached to a request to your
  desktop.
- Signing in needs an internet connection the first time. After that the app
  opens offline.
- Deleting your account removes it from Firebase. Settings has the option, and
  the account deletion page on the website says exactly what it removes:
  https://desktopwebsite.vercel.app/delete-account

Google acts as a data processor for this. Their terms and privacy policy apply
to the account data they hold.

## Cost figures

The token counts Kravinn shows are **real**: they are read from your agents'
session transcripts, message by message, and each message is counted once.

The **dollar figure is an estimate.** Kravinn multiplies those token counts by
published per-model rates held in the app, applying the usual higher rate to
cache writes and lower rate to cache reads. It is not a bill, it is not fetched
from any provider, and a model whose rate the app does not know is reported as
unpriced rather than as free. Kravinn has no payment integration and never
charges you. Do not use these figures for invoicing or accounting.

## How long anything is kept

- **Your account** — until you delete it. Deleting it removes the record from
  Firebase; we keep no copy.
- **On your devices** — until you delete the files. Kravinn does not expire
  them, because they are yours and not ours to remove.
- **Sign-in times** — Firebase records when you sign in, and holds those
  records for as long as the account exists.

There is nothing else to retain. We hold no project data, so there is no
retention period to state for it.

## If something goes wrong

If personal data we hold is exposed, we will notify the Data Protection Board
of India and every affected person, as India's DPDP Act requires, and tell you
what happened and what to do about it.

The realistic scope of any breach on our side is email addresses, because that
is all we hold. Your code, your git history and your agents' logs are on your
own machines and are not ours to lose.

## Age

**You must be 18 or over to create a Kravinn account.** India's DPDP Act treats
anyone under 18 as a child and requires verifiable parental consent before their
data may be processed. We are not set up to obtain that, so we do not accept
accounts from under-18s and we do not knowingly collect personal data from
children.

The age limit is about the account, not the software. The desktop app has no
sign-in and collects nothing about you — it reads files on your own machine and
sends them to a phone you have approved. There is no personal data for us to
process, so there is nothing for an age limit to protect.

We do not track users, profile behaviour, or serve advertising to anyone, of
any age.

## Where your account data goes

Firebase Authentication is operated by Google and may store your email address
on servers outside India. Under the DPDP Act this transfer is permitted except
to countries the Government has restricted. No project data is transferred
anywhere — it never leaves your devices.

## Scanning code you do not own

If you scan a repository belonging to an employer or client, their contract
with you governs what you may do with that code. Kravinn keeps everything
local, which helps, but it is your responsibility to confirm you are permitted
to use tools that read the source.

**A repository's git history contains other people's names and email
addresses.** Kravinn reads them and shows them on your paired phone. Those
people are not Kravinn users and have not agreed to anything.

We think this is defensible, and here is exactly why, so you can judge it
yourself: that data is already on your machine, it stays on your machine, and
Kravinn — the company — never receives it and could not produce it if asked.
For that data you are the one deciding what happens to it, not us. If you are
scanning a repository whose history contains colleagues' details, satisfy
yourself that you are entitled to read it with the tools you choose.

## Your rights

The only personal data Kravinn holds about you is your email address, held by
Firebase so you can sign in. Everything else is on your own devices, where you
already have every right over it.

**Over your account:**

- **Access** — the address you signed up with is shown in Settings.
- **Correction** — sign in with a different address, or ask us to change it.
- **Erasure** — Settings has account deletion. It removes the account from
  Firebase, and makes the phone forget the computer it was paired with and the
  project list, so nobody who signs in after you inherits them. You can also
  request deletion without installing the app, at the address below.
- **Withdraw consent** — deleting the account withdraws it. There is no other
  processing to withdraw from.
- **Nominate** — under India's DPDP Act you may nominate another person to
  exercise these rights on your behalf if you die or become incapacitated.
  Write to the address below.
- **Grievance redressal** — write to the contact below. If you are not
  satisfied with the response, you may complain to the Data Protection Board of
  India.

**Over what is on your machines:**

- **Access** — what Kravinn worked out about a project is plain JSON, in
  `%APPDATA%\.kravinn\projects\`. Read it directly.
- **Deletion** — delete that folder. Kravinn writes nothing into your project
  itself, so there is nothing to remove from your code.
- **Portability** — it is already JSON.

For personal data belonging to other people — git author names and addresses —
see *Scanning code you do not own*, below.

## Contact

India's DPDP Act requires us to publish someone who will answer questions about
how your data is handled, and who will deal with complaints. That is:

| | |
| --- | --- |
| **Grievance officer** | Yahiya |
| **Email** | kravinn.app@gmail.com |
| **Responds within** | 30 days |

Write to that address for anything in this notice: a question, a correction, a
deletion request, a nomination, or a complaint. You can request deletion of
your account this way without installing the app.

If you are not satisfied with how we handle a complaint, you may take it to the
**Data Protection Board of India**.

## Changes to this notice

If we change what Kravinn does with data, this notice changes with it, and the
date at the top changes too. It is generated from the same file that ships with
the source code, so the published version and the shipped version cannot drift
apart.
