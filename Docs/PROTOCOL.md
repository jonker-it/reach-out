# Reach protocol (v1, encrypted)

The relay introduces two Reach clients to each other. After the introduction
the two PCs talk directly over their own encrypted link. When no direct path
works (symmetric NAT, UDP blocked) the relay passes their packets on (relay
fallback, section "Relay 1.4"); they stay encrypted end to end, so the relay
cannot read screen data, input or files.

Transport: UDP, default port 47800, one message per datagram; or the TCP
fallback ports (default 8445, then 443, then 80) with a 2-byte length in front of each message
(section "Relay 1.4"). The first byte
of every datagram says what it is:

| Byte | Name | Direction |
|---|---|---|
| `$10` | RELAY_HELLO | client to relay, handshake |
| `$11` | RELAY_WELCOME | relay to client, handshake answer |
| `$12` | RELAY_DATA | both ways, encrypted text command |
| `$13` | RELAY_RESET | relay to client: "unknown session, handshake again" |
| `$14` | RELAY_FORWARD | both ways: one PEER_DATA packet the relay passes to the partner (relay 1.4) |
| `$C0` | PEER_DATA | PC to PC, every packet of the direct link, encrypted |

All cryptography is Windows CNG (`bcrypt.dll`, Windows 10 or later), in
`Reach\ReachCrypto.pas`, which both programs share.

## 1. Client to relay: secure session

The relay has a long-term ECDSA P-256 key in `ReachRelay.key` (created on first
start; keep it private). Its public key is written to `ReachRelay.pub.txt` and
its fingerprint is shown on the dashboard.

1. Client sends `RELAY_HELLO`: `[$10][version=1][client ECDH P-256 public key:64][random:16]`.
   It uses a fresh ECDH key for every attempt and repeats every 2 s until answered.
2. Relay answers `RELAY_WELCOME`:
   `[$11][1][relay ECDH public key:64][relay identity key:64][signature:64]`.
   The signature is ECDSA P-256 over SHA-256 of
   `"REACH-RELAY-HANDSHAKE-V1" || client eph || client random || relay eph || relay identity key`.
3. Client checks the identity key against `Key=` under `[Relay]` in `Reach.ini`.
   If that is empty, it pins the first key it sees and saves it there (trust on
   first use). A different key stops the client; it will not talk to that relay.
4. Both sides compute the ECDH secret and derive two AES-256 keys with
   HKDF-SHA-256 (salt = client random, info `reach relay c2s v1` / `reach relay s2c v1`).

Public keys are 64 bytes (X || Y, big-endian). Shared secrets are used
big-endian (CNG returns them little-endian; ReachCrypto reverses them).

### Encrypted packets (relay and peer alike)

`[type][counter:8][ciphertext][tag:16]`, AES-256-GCM. The 12-byte nonce is a
4-byte direction label plus the 8-byte counter, so the two directions never
share a nonce. The 9-byte header is authenticated data. Counters start at 1;
the receiver rejects repeats and anything more than 64 packets older than the
newest one (replay protection). Packets that fail any check are dropped.

### Commands inside RELAY_DATA (UTF-8 text, fields separated by one space)

Client to relay:

| Command | Meaning |
|---|---|
| `HELLO <id or 0> <lanip> <lanport> <partnerkey> <relayip>` | Register or keep alive, every 20 s. `partnerkey` is the client's current ECDH public key for the PC-to-PC link (128 hex digits); `relayip` is the address the client used to reach the relay (shown on the dashboard). |
| `LICENSE <key>` | Present a license (one token, no spaces). The built-in free key `REACH-FREE` always works and is sent automatically; a paid key is a signed token. Sent again after every new handshake. |
| `LOGOUT` | Drop the presented license. |
| `CONNECT <id> <lanip> <lanport> <partnerkey>` | A client with a valid license asks to be introduced to that ID. |
| `PING <token>` | Server test button. |
| `SESSION START <partnerid> <H or V>` / `SESSION END` | Statistics only: H = helped PC, V = helper. |
| `PIN <id> <secret>` | Keep `<id>` for this PC indefinitely. `secret` is 64 hex digits the client generates once and keeps in its user Reach.ini. The relay stores only its SHA-256 (PinnedIDs.txt in the data folder); later only the same secret can claim the ID again. Reach sends it after every ID message until the ID shows as pinned. |
| `UNPIN` | The current ID becomes a normal one-time ID again (10 minutes from now). |
| `BOOKPUT <secret> <stamp> <part> <total> <base64>` | Store one part of the helper's address book (see Address book sync below). `secret` is 64 hex digits derived from the sync secret the helper copies between their own PCs (see below); the relay keeps only its SHA-256. `stamp` is the client's version of the book (1 or more, e.g. Unix ms), `part` 0 to `total`-1, `total` 1 to 16, all three plain decimal digits without leading zeros; `base64` 1 to 900 characters of `A-Z a-z 0-9 + / =` (the book, encrypted by the client). |
| `BOOKGET <secret>` | Ask for the stored address book of that sync secret. |
| `BYE` | Reach is closing. |

Relay to client:

| Command | Meaning |
|---|---|
| `ID <id> <seconds left>` | Your one-time 9-digit ID (shown as `123 456 789`), from the system's cryptographic RNG. Answer to every HELLO, and sent unasked when the ID is replaced. `ID <id> pinned` for a pinned ID. |
| `PIN OK <id>` / `UNPIN OK` | Answers to PIN and UNPIN. |
| `ERR PIN <BAD_REQUEST, NOT_READY or TAKEN>` | PIN refused: malformed, sent before HELLO, or the ID is pinned with another secret / in use by another PC. |
| `BOOKPART OK <stamp> <part>` | One BOOKPUT part accepted. |
| `BOOKPUT OK <stamp>` | All parts of that stamp are in and the book is stored. Sent right after the last part's `BOOKPART OK`. |
| `BOOK <stamp> <part> <total> <base64>` | Answer to BOOKGET, one datagram per part. `BOOK 0 0 0 -` when there is no book for that secret. |
| `ERR BOOK_OLDER <stored stamp>` / `ERR BOOK_FULL` / `ERR BOOK_RATE` | BOOKPUT refused: the stored book has a newer stamp; the relay holds 2000 books already (only refused for a secret with no book yet); more than 40 BOOKPUT/BOOKGET from this client in 10 s, more than 20 new uploads (first parts) per minute from this IP address, or too many unfinished uploads on the relay (try again later; BOOKGET can get `ERR BOOK_RATE` too). A malformed BOOKPUT or BOOKGET gets `ERR BAD_REQUEST`. |
| `LICENSE OK <tier> <tier name> <expiry>` | License accepted. `tier` is a number (0 free, 1 pro), `expiry` is `yyyy-mm-dd` or `never`. |
| `PEER <publicip> <publicport> <lanip> <lanport> <partnerkey> <partnerid> <helper>` | The other PC's addresses and its public key. Sent to both sides; `<helper>` is always `-` now (licenses carry no identity; the check number is the trust anchor). |
| `PONG <token> <version> <online> <uptime>` | Answer to PING. |
| `ERR BAD_REQUEST` / `ERR UNKNOWN_ID` / `ERR RATE_LIMIT` / `ERR SELF` | Errors. 5 wrong IDs per minute per IP address, then `RATE_LIMIT`. |
| `ERR LICENSE <reason>` / `ERR LICENSE_RATE` / `ERR LICENSE_REQUIRED` | A paid key was refused (reason text follows); 5 refused keys per minute per IP address; CONNECT without a valid license. On `ERR LICENSE` Reach falls back to the free key. |

IDs are single use: as soon as a helper is introduced to an ID, the helped PC
gets a new one. An ID that has not been used for 10 minutes is replaced too.
A pinned ID (see PIN) is the exception: it never expires and is not used up,
and the relay keeps it reserved while its PC is offline.
The relay forgets clients it has not heard from for 60 s. Each IP address may
start 30 handshakes per minute.

### Address book sync

A helper's address book (saved partner IDs with names) is synced between the
helper's own PCs through the relay. The PCs share a sync secret that the
helper copies from one PC to the other. The client encrypts the book itself,
so the relay only ever sees base64 text it cannot read.

- The relay sees the `secret` of BOOKPUT and BOOKGET in memory, so that value
  must not be the key that encrypts the book. The client derives two
  different values from the sync secret (for example HKDF-SHA-256 with two
  labels): one is sent as `secret`, the other encrypts the book and never
  leaves the PC.
- The relay files everything under SHA-256 of `secret` (hex). `secret`
  itself is never stored or logged.
- A book travels in up to 16 parts of at most 900 base64 characters, so each
  part fits in one datagram (the relay drops datagrams over 1024 bytes; a full
  part with a 13-digit stamp makes 1018 bytes, with the largest 19-digit
  stamp exactly 1024). Fields are separated by exactly one space.
- The relay collects the parts per secret and stamp in memory. When all parts
  are in it writes the book in one step to `Books\<sha-256 hex>.txt` in the
  data folder (stamp line, total line, then one line per part; written to a
  `.tmp` file, flushed to disk and then moved over the old book), replacing
  the stored book unless that one has a newer stamp (`ERR BOOK_OLDER`, sent
  after the last part's `BOOKPART OK`). An equal stamp replaces it. Uploads
  still missing parts 60 s after their first part are dropped.
- A stamp names one version of the book, so the client must not reuse a stamp
  for different content. The relay remembers a finished upload for 60 s
  after it was stored: a part sent again in that time gets `BOOKPART OK`
  plus the same final answer and nothing is written again, so a lost answer
  can be fixed by resending the last part. A part with a different `total`
  than the remembered upload of that stamp starts the upload again.
- If the relay cannot write the file it sends no final answer; the client
  tries again later.

## Licenses

A client must present a valid license before it may CONNECT to an ID. There is
no account database; keys are self-contained and checked offline.

- The built-in **free** key `REACH-FREE` always works, with no signup. Reach
  sends it automatically, so attended support works out of the box.
- A **paid** key is `REACH1-` followed by Base32 of a 76-byte blob: a 12-byte
  payload (version, tier, feature bits, expiry as days since 1970-01-01 UTC,
  and a 4-byte key id) and a 64-byte ECDSA P-256 signature. The relay signs the
  payload with its own identity key (`ReachRelay.key`) and verifies it with the
  matching public key, so it checks the signature and expiry with no network
  call and no key list. Higher tiers are meant to unlock extra features later.

Paid keys are minted in Reach Out Relay server Manager (control command `LICENSENEW`), or
on the relay with `MakeLicense` in `RelayLicenses.pas`. Because a key is bound
to the relay's signing key, keys only validate on the relay that issued them.

## 2. PC to PC: encrypted direct link

1. After `PEER`, each PC computes ECDH(own partner key, partner's key) and
   derives two AES-256 keys with HKDF-SHA-256 (salt = SHA-256 of both public
   keys in sorted order, info `reach peer low-to-high v1` / `reach peer high-to-low v1`).
2. The helped person sees who wants to connect and chooses **View only**,
   **Allow control** or **Deny** (no answer in 30 s, Enter or Escape = Deny).
   During the session the host sends `PKT_MODE` ($87, then 0 view only,
   1 control, 2 paused) and ignores all input unless control was allowed. An
   always-on-top bar offers Pause and Stop.
   `PKT_MODE` may carry two more bytes: byte 2 = 1 when admin windows are
   available; byte 3 = why there may be no picture: 0 nothing special, 1 a
   Windows security screen is up (sign-in, lock, UAC), 2 the host runs in a
   disconnected Remote Desktop session (Windows draws no desktop). The helper
   shows a banner for 1 and 2. Until the first picture arrives the helper
   shows "Waiting for an image..." in the middle of the picture area.
3. Both show a **check number**: the first 4 bytes of
   SHA-256(`"reach check number v1"` || both public keys, sorted), mod 1 000 000,
   shown as `123 456`. The helped person only clicks Yes when the helper reads
   out the same number. A relay that swapped in its own keys would produce
   different numbers on the two screens.
3. Both PCs send `PUNCH <myid>` (encrypted, `$C0`) every 200 ms for up to 10 s
   to the partner's public and LAN address, from the same socket they use for
   the relay. The first address that answers `PUNCHACK` wins.
4. From here everything is `PEER_DATA`: text commands `MSG`, `PING` and `BYE`,
   and the binary screen-sharing packets of `ReachFrames.pas` (inner first
   byte `$81`-`$8B`). The relay is out of the picture.

Each PC makes a new partner key after every session, so keys exist only in
memory for one session.

## Known limits (by design, for now)

- Hole punching fails when either side is behind a symmetric NAT (some
  corporate networks and mobile carriers). Since relay 1.4 the session then
  goes through the relay (relay fallback), at about 2 Mbit/s each way when
  both PCs have free licenses.
- Helper passwords have no second factor (TOTP) yet.

## Service and control pipe

`ReachRelay.exe` runs as the Windows service `ReachRelayService` (display
name Reach Out Relay server, automatic start, restarts on failure). Data lives in
`C:\ProgramData\Reach Relay` (folder open to SYSTEM and Administrators only):
`ReachRelay.key`, `ReachRelay.pub.txt`, `ReachRelay.ini`
(`[Relay] Port=47800`) and `ReachRelay.log`. (Licenses need no stored list, so
there is no accounts file any more.) Synced address books are in its `Books`
subfolder.

Reach Out Relay server Manager talks to the service over the named pipe
`\\.\pipe\ReachRelayControl`, which only SYSTEM and Administrators can open.
One request, one answer, fields separated by tabs: `STATUS`, `EVENTS <n>`,
`LICENSENEW <tier> <days>` (mints and returns a signed key; days 0 = never
expires) and `FIREWALL`. Answers are `OK`, `ERR<tab>message` or the requested
text.

`ReachRelay.exe /console` runs the same relay in a console window with a live
dashboard, for testing (stop the service first; run as administrator).

## Firewall

The relay needs inbound UDP on its port in **both** Windows Firewall (the
dashboard shows the rule status; press F, as administrator, to add one) and
the VPS provider's own firewall in their control panel. Clients need nothing
opened.

## Licenses: registration, PCs per key, revoking

`LICENSE <key> [<pc>]` now carries a second token: a 64-hex fingerprint of the PC (SHA-256 of Windows' MachineGuid with a fixed prefix). Keys minted with a number of PCs (payload bytes 2..3, little-endian; 0 = no limit, as for keys made before this) work on at most that many different PCs; the relay remembers them in `Activations.txt`. Refusals: `ERR LICENSE This license key was revoked`, `ERR LICENSE This license key is already in use on N PC(s), the number it was issued for`, `ERR LICENSE Update Reach Out to use this license key` (a key with a PC limit presented without a fingerprint).

| Client to relay | Meaning |
|---|---|
| `REGISTER <base64>` | UTF-8 `kind\|plan\|pcs\|name\|company\|email\|phone\|pc`; kind `person`/`company`, plan `free`/`paid`. At most 3 per minute per IP address. |
| `REGSTATUS <request id>` | Asks whether a request was approved. |

| Relay to client | Meaning |
|---|---|
| `REGISTER KEY <key>` | A free personal license (1 PC, never expires), issued at once. |
| `REGISTER PENDING <request id>` | Waits for the owner; the id (32 hex) is the client's proof when it asks again. |
| `REGSTATUS PENDING` / `REGSTATUS KEY <key>` / `REGSTATUS DENIED` / `REGSTATUS UNKNOWN` | State of a request. |
| `ERR REGISTER_RATE` / `ERR REGISTER_FIELDS` / `ERR REGISTER_FULL` | Too many requests, missing name or e-mail, or 500 requests already waiting. |

Data files in the data folder: `Requests.txt`, `Keys.txt`, `Activations.txt` (tab-separated, written whole through a .tmp file) and `Mail.ini` (password encrypted with DPAPI for this computer).

Admin pipe (Reach Out Relay server Manager): `LICENSENEW <tier> <days> [<pcs>] [<customer>]`, `REQUESTS`, `APPROVE <id> <tier> <pcs> <days>`, `DENY <id>`, `KEYS`, `KEYPCS <key id>`, `REVOKE <key id>`, `UNREVOKE <key id>`, `RELEASE <key id> <pc or *>`, `MAILGET`, `MAILSET <host> <port> <tls> <user> <from> <to> [<password>]`, `MAILTEST`. Every registration sends an e-mail to the owner when e-mail is set up (sent with Windows PowerShell's Send-MailMessage, so no OpenSSL files are needed).

## Customers, server licenses and branding (2026-10-04)

Registration rules (checked by the relay in `REGISTER`; Reach Out checks the
same with its built-in list first):

- **Home** (`person`): a personal e-mail domain (the list in
  `PersonalMailDomains.txt` in the data folder, edited in the Manager;
  `name.*` matches every top-level domain). One home license per person
  (normalised e-mail address) and per PC. A free one may be upgraded to a paid
  one (the old key is then marked replaced); an expired paid one may be
  renewed. The same person on the same PC asking for a free license again gets
  the key it already has.
- **Business** (`company`): never a personal domain; one business key per
  e-mail domain (an expired one may be ordered anew).

| Relay to client | Meaning |
|---|---|
| `ERR REGISTER_HOME_MAIL <domain>` | A home license with a business address. |
| `ERR REGISTER_BUSINESS_MAIL <domain>` | A business license with a personal address. |
| `ERR REGISTER_PERSON_EXISTS <j...@domain>` | That person or PC already has a home license; the relay e-mails that key again to the address it was registered with (never to the asker). |
| `ERR REGISTER_PENDING_EXISTS` | An order of this person or PC is still waiting. |
| `ERR REGISTER_DOMAIN_EXISTS <domain>` | That company domain already has a business key (the owner is told by e-mail). |
| `ERR REGISTER_NO_PAID` | A community relay (no server license) only issues free licenses. |
| `LICENSE OK <tier> <tier name> <expiry> <pcs>` | As before, now with the number of PCs. |
| `LICENSE RENEW <key>` | The presented key was replaced (renewal, more PCs, upgrade): Reach Out switches to `<key>` by itself. Its PCs were moved to the new key. |
| `BRAND <logo hash or -> <parts> <name base64 or ->` | Sent after every `LICENSE OK`: the company name and logo of this server (`BRAND - 0 -` = none). |
| `LOGO <hash> <part> <total> <base64>` | Answer to `LOGOGET`, one datagram per part of at most 900 characters; the logo (PNG or JPEG, at most 32 KB) is cached by Reach Out by its hash. |
| `ERR PRO_REQUIRED UNATTENDED` | CONNECT to a kept (pinned) ID when both helper and client have free licenses and the owner made unattended access a paid feature. |
| `ERR BOOK_PRO` | BOOKPUT/BOOKGET with a free license, when the owner made address book sync a paid feature. |

**Server licenses.** A customer's own relay needs one from the vendor (the
relay whose identity key is `VendorPublicKeyHex` in RelayLicenses.pas) to
accept and issue paid keys and to show a company name and logo. Text
`REACHS1-` + Base32 of payload + ECDSA P-256 signature over
`"ReachServerLicense1" + payload`; payload: `'S'`, version 1, PCs with a paid
key (2 bytes), expiry day (4), key id (4), server ID (first 8 bytes of
SHA-256 of that relay's public key), flags (bit 0 branding), name length,
name. Checked offline against the built-in vendor key; paid keys keep working
14 days after expiry. Without one the relay runs in community mode (free keys
only). Stored in `ServerLicense.txt`.

Admin pipe additions: `LICENSENEW <tier> <days> <pcs> <customer> <kind> <email>
<mail 0/1>`, `RENEW <key id> <tier> <pcs> <days> <mail 0/1>`, `RESEND <key id>`,
`DELETEKEY <key id>` (refused for good, hidden), `DELREQUEST <id>`,
`SERVERLICENSENEW <server id> <pcs> <days> <branding 0/1> <customer> <email>
<mail 0/1>` (vendor only), `SERVERLICENSESET <key or empty>`, `BRANDGET`,
`BRANDSET <name> <logo base64 | '' keep | - remove>`, `DOMAINSGET`,
`DOMAINSSET <lines>`, `RULESGET`, `RULESSET <unattended 0/1> <book 0/1>`.
`KEYS` rows gained kind, e-mail and replaced-by; `STATUS` gained `srv.*`,
`rules.*` and `brand.*` values.
**Server orders (2026-10-04).** `REGISTER` kind `server` (only on the vendor's
relay, else `ERR REGISTER_NO_SERVER`): company name and a business e-mail
domain required; field 10 is the customer's server ID when known. It waits
like a paid order; the vendor approves it with `APPROVESERVER <request id>
<server id> <pcs> <days> <branding 0/1>` (Manager: Approve on a server order),
which e-mails the server license. `REGSTATUS SERVER` tells Reach Out the order
was approved (the license is e-mailed, not applied to Reach Out). `PRICES` now
sends the currency, 16 prices (home 1/2/5/lifetime, business per PC, server
base fee, server per PC) and the server setup download link (`-` = none);
`PRICESSET` takes the same 17 values plus the link.
**Support log (2026-10-04).** The relay records each finished support session
from the helped side (RelaySessions.pas, SupportSessions.txt in the data
folder): started, ended, seconds, helper ID, helper key id, helper license
holder, helped ID, helped IP. The helper and its license are snapshotted onto
the helped record at CONNECT (TClientRec.Helper*), the start time at SESSION
START, and the row is written in EndClientSession. Screen contents are never
seen by the relay, so none are stored. Admin pipe: `SESSIONS [max]` (recent
rows, newest first, tab-separated) and `SESSIONSFILE` (the log's path). The
Manager has a Support log tab with a text filter, a date range and export to
Excel/CSV.
**Sessions in progress (2026-10-04).** STATUS gained a `[sessions]` section:
one tab-separated line per live session, listed from the helped side so each
appears once: helper id, helped id, duration, helper license holder. The
Manager shows it as a "Sessions in progress" list on the Overview tab.

**Unattended access for a free client (2026-10-05).** When the server requires
Pro for unattended access, CONNECT is refused only when the helped PC is
unattended, both helper and client have free licenses, and the rule is enabled:
`FProUnattended and Target.Unattended and (Target.Tier = free) and (C.Tier =
free)` -> `ERR PRO_REQUIRED UNATTENDED`. A paid helper can support a free
client unattended. Attended help (someone clicks Allow) is never gated.

**Push a licence to a client (2026-10-04).** Admin pipe `PUSHLICENSE <client id>
<tier> <days> <seats> [<customer>]` (Manager: Clients tab > "Give this client a
licence"): the relay mints the key (tier 0 = the built-in free key, a reset;
paid needs a server licence), records it, and sends the online client
`PUSHKEY <key>` over its secure channel. Reach Out applies it at once
(ReachNet routes PUSHKEY to OnRegister; Unit2 applies the key or resets to
free). The Manager offers Free and Pro only.
**Corporate = your own server (2026-10-04).** "Corporate" is not a key tier: it
is the version with a local instance of the server, i.e. a server license
(REACHS1-, kind `server`). The PCs on a Corporate server get Pro keys from it.
Tier byte 2 (RelayLicenses.TierCorporate) stays readable for keys minted
earlier and is reported as Pro. Manager and Reach Out's registration window
call the server order "Corporate (own server)".
**Updates, usage report, mail (2026-10-04).** Pipe `UPDATESIGN <build> <size>
<sha256> <url>` (vendor relay only) returns the signed update file
(Reach\ReachUpdateFile.pas); Reach Out fetches it over HTTPS and updates itself.
`REPORTGET` / `REPORTSET <to> <every 0-3>` / `REPORTSEND`: the usage report
(RelayReport.pas, Report.ini), sent at 07:00 daily, on Mondays or monthly.
Mail.ini `Method=smtp|graph`: graph = Microsoft 365 via Microsoft Graph sendMail
with OAuth client credentials (TenantId, ClientId, ClientSecret DPAPI-encrypted,
Mail.Send application permission). The Manager writes Mail.ini itself and tests
mail directly (RelayMail.TestMailServer / SendMailSync); MAILSET only changes
the SMTP fields.

## Relay 1.3: uptime, console pipe, feedback, pairing codes, backups (2026-10-04)

### Uptime

`Uptime.txt` in the data folder (RelayUptime.pas): one line per run of the
relay, `<start> <end>` in Unix seconds (UTC). The running relay moves its own
end forward once a minute (written through a `.tmp` file, flushed, then
moved over the old one). No beat for 3 minutes (the server slept) or a clock
jump back of more than a minute starts a new line, so that time is never
counted as up. Lines older than 90 days are dropped (at most 20000 lines).
Overlapping lines count once. STATUS gained:

| Line | Meaning |
|---|---|
| `uptime.24h=` / `uptime.7d=` / `uptime.30d=` | Percent of the time the relay ran in that window, 2 decimals, `.` as decimal point; counted from the first record when that is later than the window start; empty when not known yet (less than a minute of history). |
| `uptime.since=` | `yyyy-mm-dd` of the oldest record, empty when none. |
| `console=` | `True` when the relay runs as `ReachRelay.exe /console`. |

### Console mode and QUIT

`ReachRelay.exe /console` now serves the admin pipe too (unless another relay,
normally the service, already does: then the dashboard says so and serves
nothing), so the Manager works with the console as with the service. The
pipe thread is shut down before the relay is freed.

| Pipe request | Answer |
|---|---|
| `QUIT` | `OK`, and the console dashboard ends within a second (the process exits cleanly). In service mode: `ERR<tab>Only the console can be closed this way` (the service is stopped through Windows' service manager). |

### Support log archive

| Pipe request | Answer |
|---|---|
| `SUPPORTARCHIVE` | `OK<tab><path>`: `SupportSessions.txt.1` and `SupportSessions.txt` are joined (older first) into `<data folder>\Archive\SupportSessions-yyyymmdd-hhnnss.txt` (written to `.tmp`, flushed, then renamed). Then the sessions in memory that ended in the last 62 days are written to `SupportSessionsArchived.txt` (same way, replacing the previous one; when that fails the new archive is removed again and nothing changes), and only then are the log files deleted. SESSIONS (the Manager's list) shows no archived session, but the usage report still counts the archived sessions of the last 62 days, also after a restart, so archiving never makes a report too low. At most 5000 sessions are held in memory. |

### Feedback from Reach Out (Help > Request a feature)

Client to relay, over the secure channel:

`FEEDBACK <msgid> <part> <total> <base64>`: `msgid` 8 hex digits chosen by
the client, `part` 0 to `total`-1, `total` 1 to 8 (plain digits), `base64` 1
to 800 characters (a full part is 822 bytes plus 25 of encryption). The
joined parts are base64 of UTF-8 text: line 1 the kind (`idea`, `problem`,
`praise` or `other`; anything else counts as `other`), line 2 a reply address
(empty = anonymous), line 3 the Reach Out build, the rest the message (at
most 4000 characters).

The relay collects the parts per sender address and msgid (unfinished
messages are dropped 120 s after their first part; at most 100 in memory).
When all are in it e-mails the message (RelayMail.MailLayout, subject
`Reach Out feedback: <kind>`) to the feedback address and answers
`FEEDBACK OK <msgid>`. The answer is remembered for 120 s: a part sent again
gets the same answer and no second mail. The mail and the relay log never
contain the sender's ID or IP address.

| Relay to client | Meaning |
|---|---|
| `FEEDBACK OK <msgid>` | Delivered to the mail system. |
| `ERR FEEDBACK_RATE` | More than 5 messages per hour from this IP address, more than 60 per hour from everybody, or 100 unfinished messages in memory. |
| `ERR FEEDBACK_SIZE` | More than 8 parts, a part over 800 characters, or a message over 4000 characters. |
| `ERR FEEDBACK_MAIL` | E-mail is not set up on this server (checked at the first part already, after the rate limits; the relay reads its mail settings for this at most every 30 s, and again after FEEDBACKSET). |
| `ERR BAD_REQUEST` | Malformed (also: fewer than 4 lines, or an empty message). |

The feedback address is Mail.ini `[Mail] FeedbackTo` (TMailSettings.FeedbackTo).
Empty means `info@arnoldit.nl` on every relay; a server owner may set
another address.

| Pipe request | Answer |
|---|---|
| `FEEDBACKGET` | The address feedback goes to: the stored one, or the default above when none is stored. When there is no address at all the answer is empty, which the pipe turns into `OK`. |
| `FEEDBACKSET<tab><address>` | `OK`; `''` = the default; several addresses separated by `;`. Each must be a valid e-mail address. Only this key of Mail.ini is written. |

### Address book pairing codes

A helper adds a PC to address book sync with a short code instead of copying
the 64-hex sync secret. Client side: the code is 8 characters from
`ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, shown as `XXXX-XXXX`;
`K` = `Pbkdf2Sha256(code without the dash, uppercase, TextBytes('reach-book-pair'),
100000, 48)`; the key is bytes 0-31 of `K`, `id` = `BytesToHex` of bytes 32-47
(32 hex digits). `blob` = AES-256-GCM of the 64-hex sync secret with that key,
as nonce (12) + ciphertext + tag (16), base64. Neither the code nor the secret
passes the relay in plain text, and outsiders cannot guess a code (10 GETs per
minute per address, 10 minutes, used once). Every 32-byte block of PBKDF2
costs the full 100000 iterations, so `id` is as slow to compute as the key:
whoever runs the relay and sees the ids would need about 2^40 x 100000
iterations to find a code, far too slow to be useful (with a fast hash as
`id` this took minutes). The relay only stores and compares `id`.

| Client to relay | Answer |
|---|---|
| `BOOKPAIR PUT <id> <base64>` | `BOOKPAIR OK <id>`. Only for a client with a license, under the same rule as BOOKPUT (`ERR BOOKPAIR_PRO` when the owner made sync a paid feature and the client has a free license, or when no license was presented yet). The same id again replaces the entry. `base64` at most 256 characters. |
| `BOOKPAIR GET <id>` | `BOOKPAIR DATA <id> <base64>` or `BOOKPAIR NONE <id>` (unknown, expired or used). |
| (errors) | `ERR BOOKPAIR_RATE` (more than 10 PUT or 10 GET per minute per IP address, or 500 codes stored), `ERR BOOKPAIR_BAD` (malformed: an id that is not 32 hex digits, a bad blob, an unknown sub-command). |

Entries live 10 minutes and are used once: after the first successful GET
only the same IP address gets the data again, for 30 s (so a lost answer can
be asked for again), and then the entry is gone. Reach Out (ReachNet) routes
answers starting with `BOOKPAIR` or `ERR BOOKPAIR_` to TBookSync, and answers
starting with `FEEDBACK` or `ERR FEEDBACK_` to the main window.

### Backups (RelayBackup.pas)

A backup is one `.rrb` file, named `ReachRelay-<server ID>-yyyymmdd-hhnnss.rrb`:
ASCII `RRBK1`, a 16-byte salt, a 12-byte nonce, the AES-256-GCM ciphertext
and its 16-byte tag (the first 33 bytes are authenticated data too). Key =
`Pbkdf2Sha256(password, salt, 200000, 32)`; the password has at least 8
characters. The plaintext is a ZIP with `manifest.ini` (format 1, server ID,
relay version, created, computer, data folder, and `FileN=<size>|<sha-256>|<path>`
for every file), `secrets.ini` (the DPAPI-protected values in plain text, as
hex of UTF-8: Mail.ini Password and ClientSecret, and Manager.ini's Web site
upload password when the account making the backup can read it) and every
file of the data folder under `data/`, except `*.log` (also `*.log.N`),
`*.tmp`, `~*` and the top-level `Backups` folder. The archived support logs
(`Archive\`) are in it: they are the support history the owner bills from
(a change from the first 1.3 design, which left them out). A file whose name
a restore would refuse to write (a name part starting or ending with a
space, a path over 400 characters) is left out and named, so it never makes
every backup fail. `ReachRelay.key` must be there. The relay is a 32-bit
program and a backup is made and checked in memory: a single file over 32 MB
is left out (named in the manifest and the result), more than 64 MB in all
is refused, and a `.rrb` over 96 MB is not read.

Making one: the file list and the file contents are read while the relay's
lock is held (a consistent copy, held only for that moment), then zipped
(the ZIP buffer itself becomes the plaintext, no second copy), encrypted,
written to `<name>.tmp`, flushed and renamed, then read back and checked
completely (decrypted, every file's size and SHA-256) before it counts as
made. Old backups are removed so that `Keep` are left per server ID; stale
`.rrb.tmp` files older than a day are removed too.

Restoring (Manager, relay stopped): refused while any relay runs. Every
relay (service or console) holds the mutex `Global\ReachRelayDataInUse`
(RelayBackup.RelayRunningMutex) from its start to the very end of its
shutdown; the restore also refuses while the Manager's pipe exists (any
answer but "no such pipe") or while the service is in any state but stopped
(also "stopping"), and checks all of this again right before it changes
anything. Then: decrypt and check every file first; then the current data
folder (with Archive) is copied to `<data folder>.before-restore-yyyymmdd-hhnnss`
(SYSTEM and Administrators only); files that are not in the backup are
removed (logs, Backups and Archive stay: an archive made after the backup is
never removed), the backup's files are written (each through a `.tmp` file);
`Uptime.txt` becomes the union of the backup's and the current runs (so the
time between the backup and the restore still counts as up); Mail.ini's
secrets are protected again with DPAPI for this computer
(RelayMail.SaveMailSettings), the automatic backup password becomes the
restore password when the stored one cannot be read here, and the upload
password is protected for the restoring user. When writing fails halfway the
old files are put back from the copy and the report only says why nothing
was restored. The report starts with a WARNING when the backup holds another
relay identity than the data folder had (expected only when the relay was
just installed to restore onto; the old key stays in the before-restore
folder), and names what is left to do: a Microsoft 365 certificate (it lives
in the computer's certificate store), the firewall rule, DNS when the
computer changed, and starting the service.

Settings in `Backup.ini` (UTF-8, written whole through a `.tmp` file):
`Enabled`, `Hour` (0-23, default 3), `Keep` (1-365, default 14), `Folder`
(`''` = `<data folder>\Backups`; a full path, not inside the data folder
except its Backups folder; the service checks it can write there), `Sftp`,
`SftpHost`, `SftpPort` (22), `SftpUser`, `SftpFolder`, `Password` (DPAPI,
machine scope), `LastTime`, `LastResult`. Saving the settings (BACKUPSET,
SaveBackupSettings) never writes `LastTime` and `LastResult`; only the
result of a backup does (SaveBackupResult), so a result that arrives while
the settings are being checked is never overwritten.

The automatic backup runs on its own thread at each turn of its schedule
(Backup.ini `Days` and `Hours`, see 2026-10-07; also later when the relay was
not running at that hour), at most one attempt in 55 minutes; a failed one (`LastResult` starting with `FAILED:`,
also one the Manager recorded) is tried again an hour later, twice.
`LastTime` only moves when an attempt is over, so a backup cut short by a
stop or a crash is made again after the start. A failed BACKUPNOW leaves
`LastTime` as it was (`LastResult` = `FAILED (Back up now, <when>): ...`),
so it never takes the place of that day's automatic backup. A failure is
logged and never stops the relay. Stopping the relay (service or console)
first tells it to stop (TRelay.RequestStop), so a backup in progress ends
soon instead of making the stop wait for it.

The SFTP copy uses Windows' OpenSSH client (`sftp.exe`, from Sysnative for
the 32-bit relay) with the Manager's Web site upload key: for each run the
key `<data folder>\upload_ed25519` is copied to `~sftpkey-<thread>.tmp` in
the data folder by the account that runs it (OpenSSH only uses a key file
owned by Administrators, SYSTEM or the account running it; the Manager made
the original, so the service, Local System, could not use it), and that copy
is removed afterwards. `known_hosts` with `accept-new`; both are given in a
temporary ssh config file (`-F`, so paths with spaces can be quoted) and a
batch file without a byte order mark, run in the backup folder: `-mkdir` for
each folder level, `cd`, `put` as `<name>.part`, `rename`, then `ls -1`; old
copies of this server beyond `Keep` are removed there too. `sftp.exe`
inherits only its standard input and output (a handle list, never the
relay's UDP socket) and runs in a job object that ends it and the `ssh.exe`
it starts when it is stopped. Time limit 15 minutes; it stops when the relay
stops.

| Pipe request | Answer |
|---|---|
| `BACKUPGET` | `enabled(0/1)<tab>hour<tab>keep<tab>folder<tab>sftp(0/1)<tab>sftphost<tab>sftpport<tab>sftpuser<tab>sftpfolder<tab>passwordset(0/1)<tab>lasttime(yyyy-mm-dd hh:nn or '')<tab>lastresult` |
| `BACKUPSET<tab>enabled<tab>hour<tab>keep<tab>folder<tab>sftp<tab>sftphost<tab>sftpport<tab>sftpuser<tab>sftpfolder<tab>password` | `OK` or `ERR<tab>reason`; an empty password keeps the stored one; switching on needs a password; the folder and SFTP fields (and the SSH key) are checked. |
| `BACKUPNOW` | `OK<tab><file><tab><result>` or `ERR<tab><reason>`. The backup is made at once (a few seconds); with SFTP on, the copy runs in the background and `lastresult` of BACKUPGET tells how it went. `ERR` while another backup is busy. |
## Session reports (Corporate, 2026-10-05)

When a helper's session ends (the helper sends `SESSION END`, or its client
is removed) and the session lasted at least 30 s, a relay that may issue paid
keys (the vendor's relay, or a valid server license) asks the helper for a
report, unless the owner switched it off (ReachRelay.ini `[Rules]
SessionReports=0`, Manager: Settings > Licenses > Session reports). The relay
remembers what it measured for 24 hours (at most 5000 sessions).

| Relay to client | Meaning |
|---|---|
| `REPORTASK <ref> <started> <ended> <seconds> <helped id>` | `ref` 8 hex digits; times in Unix seconds (UTC) as the relay measured them; Reach Out shows the report form. |
| `REPORT OK <msgid>` | The report is stored. |
| `ERR REPORT_OFF` | This relay takes no reports (no server license): Reach Out drops it. |
| `ERR REPORT_RATE` | More than 60 reports an hour from this IP address, or 200 unfinished uploads: try again later. |
| `ERR REPORT_SIZE` / `ERR BAD_REQUEST` | Too many or too long parts, or malformed: dropped. |
| `ERR REPORT_NOT_READY` | No ID or no license yet: try again later. |

Client to relay: `REPORT <msgid> <part> <total> <base64>`, exactly like
`FEEDBACK` (msgid 8 hex digits, at most 8 parts of 800 characters, parts
collected per IP address and msgid for 120 s, the answer remembered as long).
The joined base64 is UTF-8 text, lines separated by LF: `R1`, the relay's
`ref` or `-` (asked by Reach Out itself: an extra Pro session whose own
connection ended with it), started, ended (Unix UTC), seconds, helped ID, PC
name, helper name, customer, contact, billable `0`/`1`, minutes to bill, then
the description (the rest; at most 4000 characters). Fields are cut to 200
characters.

The relay stores one tab-separated line in `SessionReports.txt` (RelayReports.pas
lists the 17 columns; rotated at 10 MB to `.1`). With a known `ref` (and the
same IP address or ID) it uses its own times, helped ID, and the helper's
license key and holder from when the session ended (`times from` = relay);
otherwise Reach Out's times within the last 31 days (`client`). The helper's
ID is always the sender's. Reach Out keeps unsent reports in
`%APPDATA%\Reach\PendingReports.txt` and sends them when it can.

The usage report e-mail gets a "Session reports" part: billable time per
customer and every report of the period (at most 200 rows).

| Pipe request | Answer |
|---|---|
| `REPORTS [max]` | The reports, newest first, one tab-separated line each (default 5000). |
| `REPORTSFILE` | The path of `SessionReports.txt`. |
| `RULESGET` | Now `unattended<tab>book<tab>reports<tab>reports possible` (0/1). |
| `RULESSET<tab>u<tab>b[<tab>reports]` | The third value is optional (an older Manager sends two). |

STATUS gained `rules.reports=` and `rules.reportsok=` (True/False).

## Backup copies: SFTP set up apart, OneDrive for Business (2026-10-05)

The SFTP copy of the backups no longer borrows the Web site upload's setup:
its own SSH key `backup_ed25519` (made in the Manager: Settings > Backup >
Create SSH key; an older setup without one still uses `upload_ed25519`), its
own `known_hosts_backup`, or a password (Backup.ini `SftpAuth=password`,
`SftpPassword` DPAPI for this computer). With a password sftp gets its
commands on standard input and the password through `SSH_ASKPASS` (the relay
or Manager exe answers as its own helper when `RM_ASKPASS=1`; OpenSSH 8.4+).

OneDrive for Business (RelayOneDrive.pas): Backup.ini `OneDrive=1`,
`OneDriveUser` ('' = the mail sender), `OneDriveFolder` ('' = "Reach Relay
backups"). Signs in with the mail's Microsoft 365 app (app-only; needs the
application permission Files.ReadWrite.All with admin consent), uploads with
an upload session in 5 MB parts, and removes this server's copies beyond Keep.

| Pipe request | Change |
|---|---|
| `BACKUPGET` | 5 more fields: sftp-with-password (0/1), sftp password set (0/1), onedrive (0/1), onedrive user, onedrive folder. |
| `BACKUPSET` | 5 more (optional) values: sftp-with-password, sftp password ('' = keep), onedrive, onedrive user, onedrive folder. |

The "last result" while copying reads "Copying to SFTP server x / OneDrive...";
a failed copy contains "copy FAILED".

## Relay 1.4: TCP fallback, relay fallback, stuck sessions, update copy (2026-10-06)

### TCP fallback port

Some networks block UDP (phone hotspots, hotels, company networks): Reach Out
then hangs on "Connecting to server". The relay also listens on one or more
TCP ports, `ReachRelay.ini [Relay] TcpPort` (comma separated in order of
preference, at most 4, default `8445,443,80`, `0` = off; Manager: Settings >
Ports). A port another program holds (a web server on 443) is skipped; the
relay listens on the others (or UDP only) and STATUS says why (`tcp.error`).

On TCP every message is the same bytes as one UDP datagram, preceded by its
length as 2 bytes, big-endian (1 to 4096; more than 1024 only for
`RELAY_FORWARD`). Handshake, commands and replies are unchanged. A connection
that sends no `RELAY_HELLO` within 30 s is closed. A client's TCP connection
closes when the relay forgets the client (BYE, 60 s silence); when the
connection closes the relay forgets the client.

Client: three handshakes on UDP without an answer (6 s), then TCP on the
first fallback port (connect timeout 5 s). A TCP connection that answers no
handshake within three tries is closed (another program on that port). A
failed port: the next one at once; after the last one the client goes back
to UDP and tries the first TCP port again after 30 s. When the TCP connection
drops the client starts over on UDP.

| Relay to client | Meaning |
|---|---|
| `PORTS <udp> <tcp,tcp,...>` | Sent once after the first HELLO: the relay's UDP port and the TCP fallback ports it really listens on, comma separated in order (`0` = none). Reach Out keeps them in `Reach.ini [Relay] TcpPort` (default `8445,443,80`; a customer build may have `TcpPort=` built in). |

### Relay fallback (relay forwarding)

`PEER` gained a ninth field: `U` = the other PC is on UDP, `T` = it is on the
TCP fallback. A relay that sends it passes packets between the two PCs it
introduced:

`[$14 RELAY_FORWARD][PEER_DATA packet]`, client to relay: the relay sends the
same bytes, unchanged, to the PC this client was last introduced to (CONNECT
links both ways; the link ends when either one is forgotten or one of them is
introduced to another PC). Anything from an unknown sender, a sender without
partner, or not wrapping a `$C0` packet is dropped. The relay cannot read the
inner packet: it is sealed with the two PCs' own key.

Speed: when both PCs present a free license, at most about 2 Mbit/s each way
(token bucket of 256 KB/s, burst 512 KB, per sender); a paid license on either
PC: no limit. Over TCP, forwarded packets are dropped (never commands) when
more than 1 MB is waiting for that client; above 4 MB the connection closes.

Client: the peer link's "address" `''` means "through the relay". On `PEER`
with `T`, or when this client is on TCP, it punches only through the relay
(`PUNCH` sealed as usual, wrapped in `$14`). On UDP it punches directly as
before and, after 15 tries (3 s) without an answer, also through the relay;
the first path that answers (`PUNCHACK`) is kept. A peer packet that arrives
wrapped in `$14` from the relay is handled as coming from `''`. Without the
ninth field (an older relay) there is no relay fallback.

### Stuck sessions

The helped PC used to stay "in a session" with a helper that vanished without
`BYE` and refused every new helper.

- `PING` over the peer link every 5 s (was 15 s).
- No packet from the partner for 35 s: the session ends (OnDisconnected).
- A `PEER` while in a session whose partner has been quiet for 12 s ends that
  session and accepts the new partner (with the partner key the relay just
  handed out).
- When the relay forgets a client (BYE, 60 s silence, TCP closed) it tells the
  PC that client was introduced to: `PARTNER GONE <id>` (relay to client).
  Reach Out ends the session only when its own link has also been quiet for
  5 s (the partner may only have lost the relay); while punching it fails at
  once.

### Update copy for Corporate

A relay with a valid server license (not the vendor's) keeps a copy of the
Reach Out updates for its own PCs: `ReachRelay.ini [Updates] Mirror=1`
(default) and `Source=` (empty = `https://arnoldit.nl/downloads/reach/update.txt`).
Every 3 hours (first 2 minutes after the start, or at once after MIRRORNOW) it
fetches the update file, checks the vendor's signature (ReachUpdateFile), and
when it names a newer build it downloads that Reach.exe, checks size and
SHA-256, and stores both in `<data folder>\Updates` (Reach.exe first, then
update.txt, each through a `.part` file), plus `ReachSetup.exe` from the same
web folder (best effort, for new PCs).

The relay serves them on its TCP fallback port to plain HTTP requests (a
request starting with `GET ` or `HEAD`; a Reach Out frame never starts with
`G` or `H`): `/reach/update.txt`, `/reach/Reach.exe`, `/reach/ReachSetup.exe`,
`404` for anything else or while the copy is off. One request per connection.

Reach Out: the update address is Reach.ini `[Update] Url`, else the one built
into a customer build (`[Update] Url=http://<server>:<tcp>/reach/update.txt`,
added by "Make Reach Out for this server" while the relay serves a copy),
else the vendor's. `http://` is allowed now: the file is signed and the
download checked against it. When the address ends in `/reach/update.txt` and
is not the vendor's, Reach.exe is fetched from the same folder instead of the
`url=` in the file. Unchanged: only Pro and Corporate install by themselves;
free copies only get a notice.

| Pipe request | Answer |
|---|---|
| `MIRRORGET` | `on(0/1)<tab>source<tab>build kept(0 = none)<tab>last fetch (yyyy-mm-dd hh:nn or '')<tab>result<tab>serving(0/1)<tab>tcp port` |
| `MIRRORSET<tab>on<tab>source` | `OK`; source `''` = the vendor's. |
| `MIRRORNOW` | `OK` (fetch within a second), or `ERR` when this relay keeps no copy. |

STATUS gained `tcpport=` (the ports set), `tcp.ports=` (those listening), `tcp.listening=`, `tcp.error=`, `tcp.clients=`,
`fwd.packets=`, `fwd.bytes=`, `fwd.dropped=`, `fwd.pairs=` (sessions going
through the relay now), `fwtcp.known/allowed/rule/block=` (Windows Firewall
for the TCP port), `mirror.on=`, `mirror.serving=`, `mirror.build=`. A client
row's state says ", through the relay" while its session is forwarded.


## 2026-10-07: port 80, backup schedule, several frames in flight

### Port 80 in the TCP fallback list

The default list is now `8443,443,80` (relay `DefaultTcpPorts`, Manager
`DefaultTcpPortList`, Reach Out `DefaultRelayTcpPorts`). 80 is the last way
out of networks that only let web traffic through. As with 443, a web server
that already holds 80 makes the relay skip it (STATUS `tcp.error`); a proxy
that reads plain web traffic on 80 may still stop the stream. A relay whose
`ReachRelay.ini` already has a `TcpPort` keeps that list: add 80 in Manager >
Settings > Ports. The relay setup opens TCP 80 in Windows Firewall too.

### Backup schedule

Backup.ini `[Backup]` gained `Days` (bit 0 = Monday ... bit 6 = Sunday,
default 127 = every day) and `Hours` (bit 0 = 00:00 ... bit 23 = 23:00).
`Hour` stays, written as the first hour of `Hours`; a Backup.ini without
`Hours` means every day at `Hour`, as before. A backup is due at each whole
hour the schedule names (looking back at most 8 days) when `LastTime` is
older than that turn; a failed one is tried again an hour later, twice,
unless the next turn comes first. Manager: Settings > Backup has a box per
day and an hours field (`3`, `9, 13, 17`, `8-18`, `*`), and shows the next
turn. The "no backup for days" warning now means: a turn more than a day ago
passed without a backup.

| Pipe request | Change |
|---|---|
| `BACKUPGET` | 3 more fields: days (mask), hours (mask), next turn (`yyyy-mm-dd hh:nn` or '' when off). |
| `BACKUPSET` | 2 more (optional) values: days, hours (masks; each at least one bit). Without them a changed `hour` makes it every day at that hour, an unchanged one keeps the schedule. |

### Several frames in flight (60 frames a second)

The helper's PC sets bit 1 (`capPipeline`) in `mkCaps` (bit 0 stays "can show
H.264"). The helped PC then sends `PKT_FRAME_CHUNK2` (`$8B`):

`[type][frame:4][index:2][count:2][oldest:4][payload]`

`oldest` is the oldest frame the helped PC still sends; up to 4 frames are in
flight at once. The helper ACKs (`$82`) or NACKs (`$83`) each frame on its
own, keeps complete frames until every older one is in, and hands them on
strictly in order (H.264 and tile updates build on the one before). A frame
older than `oldest` that it does not have was given up: it is dropped, and the
helped PC always starts again with a full picture or a key frame. A chunk of a
frame already handed on (or given up) is ACKed again. Without bit 1 the helped
PC sends `PKT_FRAME_CHUNK` one frame at a time, as before.

Frame rate: the helped PC looks for changes every 16 ms and starts frames at
least 14 ms (60 a second) or 30 ms (30 a second) apart. It starts at 60. Every
2 s it checks: more than a quarter of the due captures without room (frames
pile up: the line or the helper's PC cannot keep up), or capture + encode
taking over 12 ms, twice in a row: 30. At 30, three clean checks (under 5%, under
8 ms) go back to 60, at the earliest 15 s after the drop (doubling to 2
minutes; back to 15 s once 60 has held for a minute). The H.264 encoder is
made again at the new rate (0.08 bit per pixel at 60, 0.12 at 30), starting
with a key frame.

## Relay 1.5: Free and Pro (2026-10-31)

**Free version of the server = community mode.** A relay without a valid
server license (and not the vendor's relay) is the free version. On top of
"free keys only" it now:

- serves at most **10 PCs** (`CommunityMaxPCs`). A PC is the 64-hex machine
  fingerprint sent with `LICENSE <key> <pc>`; the PCs are kept in
  `KnownPCs.txt` in the data folder (`<pc>=<yyyy-mm-dd last seen>`). A PC not
  seen for 30 days (`CommunityForgetDays`) gives up its place when a new PC
  needs one. A PC that sends no fingerprint (very old Reach Out) is refused.
- ends every session after **60 minutes** (`CommunityFreeMinutes`).

A licensed relay (the Pro server) and the vendor's relay have none of these
limits. The server makes the difference between Free and Pro, not the license
keys of the PCs.

| Client to relay | Meaning |
|---|---|
| `CAPS L1` | Sent after every `LICENSE`: this Reach Out ends a session with a time limit itself. No answer (an older relay answers `ERR BAD_REQUEST`, which is only logged). |

| Relay to client | Meaning |
|---|---|
| `ERR PC_LIMIT <max>` | Answer to `LICENSE`: this community server already serves `<max>` PCs, this PC is not licensed (not counted as a failed login). Reach Out tells the user once. |
| `ERR PRO_REQUIRED PC_LIMIT <max>` | Answer to `CONNECT`: the other PC is the one refused. |
| `ERR PRO_REQUIRED UPDATE` | Answer to `CONNECT` on a free server: one of the two PCs did not send `CAPS L1` (an older Reach Out), so it would not end the session in time. |
| `ERR PRO_REQUIRED FREE_LIMIT <minutes> <seconds>` | Answer to `CONNECT`: these two PCs used their time; a new session in `<seconds>`. |
| `ERR PRO_REQUIRED DAY_LIMIT <minutes> <seconds>` | Answer to `CONNECT`: one of the two PCs used its `<minutes>` (120) of sessions for today (UTC); new time in `<seconds>`. |
| `LIMIT <seconds>` | After `PEER`, to both PCs, on the free version of the server: the session may last `<seconds>` more. Sent again when 5 minutes are left. |
| `LIMIT END` | The time is up: end the session (BYE to the partner, `SESSION END`). The relay stops forwarding for the pair. |

The `CONNECT` refusals start with `PRO_REQUIRED` so an older Reach Out also
stops trying (it shows its unattended-access text). Time is per pair of PCs
(the two fingerprints), counted from the first `CONNECT`: connecting again
within the limit gives the rest of the time, and once it is used up a new
session starts only 30 minutes later (`FreeCooldownMs`). A direct link never
passes the relay, so Reach Out ends the session itself when its own clock
(`LIMIT <seconds>`) runs out; that is why the free server only introduces PCs
that sent `CAPS L1`. When a server license is entered, PCs refused for the PC
limit get `PKT_RELAY_RESET` and present their license again.

**Daily limit.** On top of 60 minutes per session each PC has 120 minutes of
sessions a day (UTC), whoever it connects to (`CommunityDailyMinutes`). The
relay counts the time between `SESSION START` and `SESSION END` (or the end of
the limit) and sends `LIMIT` with what is left of the session or of the day,
whichever is less. The minutes are kept in `FreeUsage.dat` in the data folder
(`day=`, `<pc>=<seconds>` lines, then `sig=` with this relay's ECDSA signature
over the lines before it), saved at most once a minute and when the relay
stops, so a restart gives no new time. A file that does not match its
signature was edited: no PC gets free time until the next day.

Admin pipe: `STATUS` adds `free.community` (True = the free version),
`free.pcs`, `free.pcmax` and `free.minutes` (0 = no limit).

**2026-10-31, later the same day: final Free/Pro rules.**

- Free server: at most 5 PCs (`CommunityMaxPCs`) and 60 minutes of sessions
  per PC per UTC day (`CommunityDailyMinutes`); a PC has one session at a time.
  New `CONNECT` answers: `ERR PRO_REQUIRED BUSY` (one of the two PCs is already
  in a free session), `ERR PRO_REQUIRED DAY_LIMIT <minutes> <seconds until the
  next UTC day>`.
- `SESSION START <partnerid> <H|V> <seconds left>` (5 fields): sent by Reach
  Out when it finds the server again during a session (server restart, network
  back); `<seconds left>` is its free time left, 0 = no limit known. A free
  server starts the clock again (at most what is left of the PC's day) and
  answers `LIMIT <seconds>` or `LIMIT END`. While a session runs, Reach Out
  only lets a `LIMIT` make it shorter.
- `FreeUsage.dat` now has `gen=<n>` (raised at every save); the same number,
  signed with the relay key, is in `HKLM\SOFTWARE\Reach Out Relay` `UsageGen`.
  A missing file (while the registry value exists), a lower number, a bad
  signature or a file that cannot be written: no free time until the next UTC
  day. The day only moves forward (clock set back: that day's use stays).
- Company name: on a Pro server `BRAND` always carries the customer name from
  the server license (`ShownName`); only the vendor's relay uses its own
  Brand.ini name. A logo only when the license allows branding.
- Online license check of a Pro server, once a day (first 2 minutes after the
  start), on its own thread: `GET http://relay.arnoldit.nl:<8445|443|80>/reach/licensecheck?key=<license key id>&server=<server id>&pc=<16 hex>&n=<16 hex nonce>&pub=<the relay's public key, 128 hex>&sig=<its signature over "ReachLicenseAsk1 <KEY> <SERVER> <pc> <nonce>">`; the vendor answers only when the public key gives that server ID and the license on record was made for it.
  The vendor's relay answers `<OK|REVOKED|COPIED> <nonce> <signature>`; the
  signature (vendor key, ECDSA P-256) covers `ReachLicenseCheck1 <state> <KEY>
  <SERVER> <pc> <nonce>`. REVOKED = the key `S<key id>` is revoked in the
  vendor's registry; COPIED = another pc checked this key in the last 3 days (one mail a day per key); REVOKED is not answered for a key that was replaced by a renewal
  (`ServerChecks.txt` on the vendor: `<key id>=<pc> <yyyy-mm-dd>`). The answer
  is kept in `LicenseCheck.dat` (signed with the server's own key). REVOKED,
  COPIED, or no OK for 30 days (`LicenseOfflineDays`, counted from the last OK
  or from the day the license was entered): the server is the free version.
  STATUS adds `srv.check`, `srv.lastcheck`, `srv.lastok`, `srv.blocked`.

**Block unknown PCs (2026-10-31).** Owner rule `[Rules] KnownOnly` (Manager:
Settings > Licenses > Free and Pro, off by default): `CONNECT` is refused with
`ERR PRO_REQUIRED KNOWN_ONLY` when neither PC presented a key made on this
server (both only have the built-in free key). A customer's helper (any key
made here, also a registered free one) can still help any PC. `RULESSET` takes
it as 4th value, `RULESGET` returns it as 5th, `STATUS` adds `rules.knownonly`.
On the vendor's relay this rule is always on (`rules.knownonly=True`): it is
not a public server. Reach Out has no built-in server any more: without
`[Relay] Host` (Reach.ini, user Reach.ini, embedded config) it uses
127.0.0.1 when the service `ReachRelayService` is installed on the PC, and
otherwise asks for the address once and keeps it in the user's Reach.ini.
While the rule is on, `REGISTER` of a free personal license answers
`REGISTER PENDING` (the owner approves it) instead of `REGISTER KEY`. Revoking
or deleting a key sends `PKT_RELAY_RESET` to the PCs online with it, so they
present their license again at once.

## IT checks (2026-12-04)

The helper's IT menu asks the helped PC for checks over the session's
reliable message channel (PKT_MSG). Two message kinds, both UTF-8 text in
parts (`mfMore`) like chat:

| Kind | Name | Direction |
|---|---|---|
| 22 | `mkProbe` | helper -> helped: `<id> TAB <command> [TAB <argument>]` |
| 23 | `mkProbeResult` | helped -> helper: the answer |

`<id>` is a number the helper picks; the answer carries it back. The helped
PC only takes requests after the person allowed the session (like every
message), not while the session is paused, and not at the sign-in screen.

Commands that only read (any mode): `health` (quick versions of all below in
one answer), `disk`, `memory`, `startup`, `updates` (asks Windows Update, can
take a minute), `system`, `network`, `events` (System and Application log,
level critical/error, last 7 days), `speed` (network plus a 10 MB download
from speed.cloudflare.com).

Actions (full control only, else `ERR`): `clean <temp|update|recycle>`,
`endtask <program.exe>` (all processes of that name; Windows' own processes
are refused), `enable <id>` / `disable <id>` (startup entry; id =
`<scope>:<name>`, scope U = HKCU Run, M = HKLM Run, W = HKLM WOW6432Node Run,
UF / MF = user / common Startup folder; writes Explorer's StartupApproved
value like Task Manager), `tool <name>` (taskmgr, services, devmgmt, eventvwr,
cleanmgr, appwiz, reliability, winupdate, security, cmdadmin). An action
answers with its outcome as a first section `S Done` / `K Result <text>`,
followed by the refreshed check (disk, memory or startup); `tool` answers
with probe `action`.

Answer: first line `<id> TAB <probe> TAB OK`, or `<id> TAB <probe> TAB ERR
TAB <why>`. Then one record per line, fields separated by TAB (tabs and line
breaks inside values become spaces):

| Record | Fields | Meaning |
|---|---|---|
| `S` | title | a new section |
| `K` | label, value, level | one fact; level `g` good, `o` needs attention, `r` problem, `i` information |
| `H` | column names | starts a table |
| `R` | action, argument, link text, cells... | a table row; a non-empty action gets a link that sends `<action> TAB <argument>` |
| `N` | text | a note |

The helper decides nothing from the content except the colours and the
health summary (the worst level of all `K` lines, per section), so the
helped side can add sections and rows without a protocol change.

When Reach Out on the helped PC is not elevated, the admin parts go to the
support service's SYSTEM desktop broker (same pipe as the capture broker,
only for an allowed session): command 20 clean (`wintemp` or `update`,
answer freed bytes), 21 end a process (`<pid>`, answer `1`/`0`, Windows'
own processes refused), 22 startup entry for all users (`<id> TAB 0|1`,
HKLM scopes only, the entry must exist).

## Scripts (2026-12-04)

IT > Scripts on the helper runs a PowerShell script on the helped PC. The
helper sends the script text itself (built-in scripts are compiled into
Reach.exe from Source\Scripts, the helper's own come from
%APPDATA%\Reach\Scripts), so the helped PC needs no copy. A script starts
with header lines `# Reach-Name:`, `# Reach-Group:`, `# Reach-RunAs: admin|user`,
optional `# Reach-Reconnect: yes` and `# Reach-Info:`.

Channel kinds (PKT_MSG, UTF-8, long texts in parts with mfMore):

| Kind | Direction | Payload |
|---|---|---|
| `mkScript` = 24 | viewer -> host | `<id> TAB admin/user TAB 0/1 (reconnect) TAB <name>` LF script text |
| `mkScriptOut` = 25 | host -> viewer | `<id> TAB <kind> TAB <text>`; kind `start` (text = name), `reconnect` (the connection drops now), `out` (whole lines of output), `done` (text = exit code), `err` (did not run, text = why) |
| `mkScriptStop` = 26 | viewer -> host | `<id>`: stop that script and everything it started |

The helped PC answers `err` at the sign-in screen and when the session is
not in full control (view only, paused). Otherwise it writes the script to
a temporary .ps1 (UTF-8 with BOM, with a short preamble for UTF-8 output),
runs the 64-bit `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy
Bypass -File` hidden, in a job object (Stop ends the whole job; without
kill-on-close, so a program the script starts on purpose may outlive it),
and sends the output every 300 ms. `user` scripts run as the signed-in
user; `admin` scripts too when Reach Out runs elevated, otherwise in the
support service's SYSTEM desktop broker (allowed session only, script at
most 256 KB): command 23 start (script, answer job id or `ERR <why>`), 24
poll (job id, answer `running` or `done <code>` or `gone`, LF, new output),
25 stop (job id). The broker forgets finished jobs that nobody polled after
10 minutes.

Reconnect scripts (`0|1` = 1): before the script starts the helped PC does
what it does before a restart (keeps its ID, gives the helper a restart
ticket, `mkRestartTicket`), then sends `reconnect` and starts the script.
The helper marks the session as restarting; when the connection drops it
connects again after about 8 seconds and keeps trying, and shows the ticket
so the person is not asked again.

An older helped PC ignores `mkScript`; the helper's window says so when no
`start` came within 20 seconds.

## Sign-in screen after a restart (channel messages 20 and 21)

Both ride the end-to-end encrypted session channel like chat.

- `mkRestartTicket` = 20. Helped PC to helper, just before it restarts: 32
  random bytes, the restart ticket. The helper keeps it for 20 minutes per
  partner ID. An **empty** message 20 (0 bytes) means "restarting now, no
  ticket" (no kept ID or no support service). In both cases the helper shows
  "The other computer is restarting", closes the session itself after about
  2.5 seconds and starts reconnecting to the same ID (first try after 30 s,
  then every 15 s). A helper only acts on message 20 after it asked for the
  restart (or sent a script that reconnects).
- Helper to helped PC, first thing after reconnecting: message 20 with the 32
  bytes it kept. At the sign-in screen (Reach Out runs there as SYSTEM) this is
  the only way in besides unattended access; after the sign-in it lets that
  helper in once without the consent question, then the ticket is used up.
  The helped PC keeps only the SHA-256 of the ticket, for 15 minutes.
- `mkLogonHandover` = 21, empty. Sign-in screen copy to helper: someone signed
  in, this copy leaves and the person's own Reach Out takes the ID. The helper
  reconnects to the same ID, first try after 6 s.
- Ctrl+Alt+Del: the helper sends the keys Ctrl+Alt+End (key down/up input
  events; the Ctrl+Alt+Del button sends the same six events). The helped PC
  does not replay End while Ctrl and Alt are down; its support service sends
  the real Ctrl+Alt+Del.

## Relay 1.5 additions (2026-12-05): backup relays, WebSocket, link reports, guard

### Relay to client, after `PORTS`

- `RELAYS <host[:port],host[:port]>`: backup relays. They run with a copy of
  this relay's data folder, so they have the **same identity key**. Only sent
  when set (Manager > Network). The client keeps the list (Reach.ini [Relay]
  BackupRelays) and uses it only when this relay cannot be reached at all:
  every transport (UDP, the TCP ports, the WebSocket) tried without an
  answer, or the name cannot be found. A backup whose WELCOME carries another
  key is skipped and never pinned. On a backup the client sends a
  RELAY_HELLO to the first relay over UDP every 5 minutes (the WELCOME is
  only looked at, not answered) and goes back when no session runs.
  Both PCs of a session must be on the same relay.
- `WS <url>`: the relay's WebSocket address, `-` = none. Default (no `WS`):
  `wss://<relay name>/reach/ws`.

### WebSocket transport

After the TCP fallback ports the client opens a WebSocket (RFC 6455) to the
`WS` address, through the PC's proxy settings. The relay answers the upgrade
on its own TCP ports (`GET /reach/ws`); a web server on 443 passes it on:

```
location /reach/ws {
    proxy_pass http://127.0.0.1:8445;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header X-Real-IP $remote_addr;
    proxy_read_timeout 1h;
    proxy_send_timeout 1h;
}
```

Each relay packet (exactly the UDP datagram) is **one binary message**, with
no 2-byte length; client frames are masked, the relay's are not. The relay
answers ping with pong and close with close. It takes the client's address
from `X-Real-IP` / `X-Forwarded-For` only when the connection comes from a
proxy address (Guard.ini [Proxy] IPs, default 127.0.0.1). TLS is the web
server's; the relay handshake inside still proves the relay's key, so the
client may retry once ignoring certificate errors (a company proxy that
opens TLS).

### Client to relay

- `LINK <partner id> <D|L|R|F> <ms>`: how the link to the partner went: direct,
  on the same LAN, through the relay, failed; `ms` since PEER. Either PC may
  send it; the relay keeps the first. No answer (a relay before 1.5 answers
  `ERR BAD_REQUEST`). Without a report the relay guesses from what it
  forwarded after 60 s.

### Refusals and bans (relay side, no new packets)

An address that sends bad handshakes, guesses IDs, floods connections or
keeps failing licenses gets points; 20 points in 10 minutes bans it (15
minutes, then 2 hours, then 24 hours). A banned or blocked address gets no
answer at all (UDP) or a closed connection (TCP). A license limited to
addresses or countries answers `ERR LICENSE <why>` when used elsewhere; the
client falls back to the free license as for any bad key.

### Self-test probe (relay to relay)

`GET http://<relay>:<tcp>/reach/probe?udp=47800&tcp=8445,443,80`: the relay
tries the **asking address** (never another one) with a RELAY_HELLO on UDP
and on each TCP port (framed), 3 s each, and answers `text/plain`:

```
PROBE <the asking address>
UDP 47800 OK <key fingerprint without spaces> <ms> | NOANSWER | OTHER
TCP 8445 OK <fingerprint> <ms> | OTHER | CLOSED <why>
```

At most once per 20 s per address and 30 a minute in all; a relay can turn
answering off (ReachRelay.ini [SelfTest] AnswerProbes=0).

## Relay 1.6 (2026-12-06): primary and backup relays, free relay speed

### Relay to client

- `RELAYSPEED <kbit/s>` after `PEER`, only when both PCs have the free
  version: data the relay passes on for this pair is limited (2097 kbit/s,
  256 KB/s). A new `PEER` resets it to "no limit". Clients show it only when
  the session really goes through the relay.
- `RELAYS <host,host>` (relay 1.5) now lists the other relays of the cluster
  first (the primary, then the backups), then the hand-set backup relays,
  never the relay itself.

### Free version: no time limit (2026-12-06)

A free (community) relay no longer limits session time: it sends no `LIMIT`,
no `ERR PRO_REQUIRED DAY_LIMIT / FREE_LIMIT / BUSY / UPDATE`, and keeps no
FreeUsage.dat (`CommunityTimeLimit = False`). It still serves at most 5 PCs
(`ERR PC_LIMIT`, `ERR PRO_REQUIRED PC_LIMIT`) and passes data on at about
2 Mbit/s (`RELAYSPEED`). Clients keep handling the old messages for older
relays. `STATUS` still has `free.minutes` (now always 0).

### Server license

Byte 20 of the server license payload: bit 0 = branding (as before), bits
1-7 = relays - 1 (0 = one relay, so older licenses read as one). Older relays
only look at bit 0. The vendor's license check (`/reach/license`,
ServerChecks.txt) keeps `pc day;pc day` per license: up to *relays* PCs may
check it; a PC not heard of for CopiedAfterDays is forgotten; a new PC when
the list is full gets COPIED. The vendor relay must run 1.6 before a second
relay of one license checks in.

### Relay to relay: `/reach/cluster`

All relays of a cluster run with the same data folder copy, so the same
private key. `GET http://<relay>:<tcp>/reach/cluster?d=<base64url(nonce 12 |
tag 16 | cipher)>`; the answer body is the same form. AES-256-GCM with key
HKDF(salt "Reach relay cluster", ikm = private key blob, info
"ReachCluster1", 32); AAD "ReachCluster1 request" / "ReachCluster1 answer".
The plain text is Name=Value lines; every request has `T` (unix time, +-600 s)
and `N` (a token the answer echoes). A request that does not open earns the
caller a strike (guard); an unknown path is 404.

| C (command) | Request | Answer |
|---|---|---|
| STATUS | - | R (P/B/-), E epoch, P primary, A address, V version |
| PULL (backup to primary, every minute) | A address, H http, V version, E epoch, S hash of its bundle | H hash, B bundle (base64) when the hash differs, M0..Mn members (primary first: `address/http/role/version/epoch/lastseen/lastsync/note` joined with a vertical bar) |
| BAN (backup to primary, automatic bans) | I ip, M minutes, W why, A from | OK |
| AUDIT | F from, T to (yyyy-mm-dd) | L audit lines (base64) |

Errors: `C=ERR`, `W=<why>`. The epoch grows on every promotion; a relay that
sees a primary with a higher epoch follows it, an old primary demotes itself.
The primary refuses a new backup when the license's relays are used up.

The bundle is lines `F <name> <base64>` / `D <name>` for Guard.ini (without
[Proxy], which stays per relay), Bans.txt, Brand.ini, BrandLogo.dat and
Prices.ini, written atomically. ReachRelay.ini [Cluster] holds Role, Self,
Primary, Epoch, Hash and Host (a fingerprint of the PC: on another PC the
role is ignored, so a restored backup never becomes a second primary).
Members are kept in ClusterMembers.txt.

### Manager pipe (control)

`CLUSTERGET`, `CLUSTERSET <None|Primary|Backup> <address> <primary host:tcp>`,
`CLUSTERPROMOTE`, `AUDITALL [from] [to]` (lines `relay TAB audit fields`; a
relay that does not answer gets one NOANSWER line). On a backup, GUARDSET,
BAN, UNBAN, PLACESET, BRANDSET and PRICESSET answer `ERR Managed by the
primary relay ...`. STATUS adds `srv.servers`, `cluster.role` and
`cluster.primary`. APPROVESERVER and SERVERLICENSENEW take the number of
relays as a last argument (default 1).


## Default TCP port 8445 (2026-12-12)

The first TCP fallback port is now 8445 instead of 8443: the default list is
`8445,443,80` (relay `DefaultTcpPorts`, Manager `DefaultTcpPortList`, Reach
Out `DefaultRelayTcpPorts`). The license check and the self-test probe ask
`relay.arnoldit.nl:8445` first (then 443 / 80), a primary relay address
without a port gets `:8445`, and backup relays are probed on 8445. No
protocol change: the relay still announces its real ports in `PORTS`, so a
relay that keeps `TcpPort=8443,...` in its ReachRelay.ini keeps working with
new clients, and old clients learn 8445 from a new relay.

## Shared clipboard: pictures and copied files; folders (2026-12-15)

Channel kinds (PKT_MSG), both directions. A Reach Out without them ignores
unknown kinds, and copied files are only sent after the other PC asks for
them, so mixing versions is safe: an older PC simply gets no pictures or
copied files.

| Kind | Payload |
|---|---|
| `mkClipImage` = 27 | PNG (24-bit) of the picture on the clipboard, in parts (mfMore), at most 16 MB and 40 million pixels. Sent a few parts at a time (like files). A newer picture ends the old one early with an empty last part; the receiver cannot read the cut-short PNG and skips it |
| `mkClipFiles` = 28 | Files were copied (CF_HDROP): `[batch:4][total bytes:8][file count:4]` then UTF-8 top-level names (files or folders), LF between. Only when the files (folders expanded) are at most 2000 and 200 MB together; larger copies are not offered (the person drags them onto the window instead) |
| `mkClipFetch` = 29 | Answer to 28: `[batch:4]` send me that batch. The receiver asks at once when clipboard sharing is on. The sender only sends the last batch it offered |
| `mkClipFileOffer` = 30 | `[id:4][size:8][batch:4][UTF-8 relative path with '/']`; then `mkFileData` / `mkFileEnd` / `mkFileCancel` with the same id, as for ordinary files. The receiver saves into its own temporary folder (`%TEMP%\Reach Out\Clipboard\<session>\<batch>`, cleared after a day) |
| `mkClipFilesDone` = 31 | `[batch:4]` every file of the batch was sent (comes after the last `mkFileEnd`). The receiver puts the top-level items on its clipboard as CF_HDROP, if this is still the latest batch, so Ctrl+V pastes them |
| `mkFileRefuse` = 32 | receiver -> sender `[id:4]`: the person cancelled the incoming file; the sender stops it and drops its queue. An older sender ignores it (the receiver ignores the rest of that file anyway) |

No echo: after putting something from the other PC on its clipboard, a PC
remembers the clipboard sequence number (GetClipboardSequenceNumber) and does
not share that change back. Order when the clipboard has several formats:
files, then text, then a picture (Excel puts text and a picture).

`mkFileOffer` (3): the name may now be a relative path with `/`, for files of
a dropped folder (`Folder/sub/a.txt`). The receiver makes the folders inside
Downloads\Reach Out; every part is cleaned (no drive, no `..`, no characters
Windows refuses). An older receiver keeps only the file name.

The Unicode text clipboard (`mkClipboard` = 2) is unchanged. At the sign-in
screen (SYSTEM) the helped PC ignores 27-32 like the other clipboard and file
kinds.

## Gaming mode (2026-12-15)

Free and Pro, **direct link only**. The helper turns it on with the Gaming
button; the helped PC refuses it (and switches it off mid-session) while the
link goes through the relay. Mixing versions is safe: an older helped PC never
sends `mkGaming`, so the helper's button explains that the other PC needs a
newer Reach Out, and the new input kinds are only sent after the helped PC said
`gfOn`.

### Channel kind `mkGaming` = 33 (PKT_MSG)

| Direction | Payload |
|---|---|
| viewer -> host | `[on:1]` 1 = please turn gaming mode on, 0 = off |
| host -> viewer | `[flags:1][top fps:1][screen Hz:1]`. Sent once right after the person allows the session (announce: this PC has gaming mode), as the answer to every request, when the frame-rate level changes, and when the mouse pointer is hidden or shown again. Flags: `gfAvailable` = 1 (always set), `gfOn` = 2, `gfPointerHidden` = 4 (a program, usually a game, hid the pointer: the helper locks its mouse), `gfRelay` = 8 (refused or switched off because the link goes through the relay). `top fps` = the highest rate gaming mode may reach (screen refresh rate, 60..120); `screen Hz` = the shared screen's refresh rate |

### Input kinds (TInputEvent in PKT_INPUT, unchanged layout)

| Kind | Meaning |
|---|---|
| `ikMouseRel` = 7 | X, Y = mouse movement in counts (SendInput relative move). The viewer gathers raw-input counts for 3 ms per event |
| `ikMouseButton` = 8 | Data = button (0 left, 1 right, 2 middle, 3 X1, 4 X2) plus `gbUp` = $100 for a release; at the pointer's current place (no move first) |
| `ikMouseWheelHere` = 9 | Data = wheel delta; X = 1 for the sideways wheel; at the pointer's current place |
| `ikScanDown` = 10 / `ikScanUp` = 11 | Data = scan code (low byte) plus `gsExtended` = $100 for an E0 key; X = the virtual key (the host uses it only for Ctrl+Alt+End = Ctrl+Alt+Del). Host: SendInput with KEYEVENTF_SCANCODE. Pause (E1) and keys without a scan code still go as `ikKeyDown`/`ikKeyUp` |

The viewer sends kinds 7-9 only while its mouse is locked (pointer lock:
the helped PC reported `gfPointerHidden`, or the helper pressed Ctrl+Alt+G);
otherwise the mouse stays absolute (kinds 1-4). Keys go as 10/11 the whole
time gaming mode is on. Ctrl+Alt+G and F11 stay on the helper's PC.

### Frame rate and encoder (host side, no wire change)

- Levels 30 / 60 / top. Gaming mode starts at the rate the session has (60, or
  30 on a weak link) and only steps up to the top rate after three clean
  2-second looks (no frames waiting for room, capture + encode under 60% of
  the frame time: 5 ms at 120); two bad looks step down again. Outside gaming
  mode the top is 60 as before.
- Bitrate 0.05 bit per pixel per frame at the top level (1080p120 about
  12 Mbit/s, capped at 20), so 120 costs about a quarter more than 60.
- Encoder: CODECAPI_AVEncCommonQualityVsSpeed = 0 (fastest), hardware too.
- At most 3 frames in flight instead of 4: less queued on the link.
- A thread with a high-resolution waitable timer posts a tick every 2 ms; with
  graphics-card capture an unchanged screen costs almost nothing (DXGI
  timeout = keep the last picture), so a new frame goes out within ~2 ms of
  being drawn.

## Faster message channel (2026-12-18)

The reliable message channel (`PKT_MSG` / `PKT_MSG_ACK`, chat, clipboard,
files) is unchanged on the wire except for one optional addition:

- `PKT_MSG_ACK` may be 37 bytes instead of 5: `[type][delivered:4][bitmap:32]`.
  Bit `i` (byte `i div 8`, bit `i mod 8`, least significant first) set means
  message `delivered + 2 + i` arrived ahead of a gap and is kept. A sender that
  reads only the first 5 bytes still works (older Reach Out does just that).
  The receiver adds the bitmap only while it holds messages ahead of a gap.
- The receiver acknowledges at once (not on its next 10 ms tick) after every
  4 messages, after a message ahead of a gap, after a resend it already had,
  and while it fills a gap. Its timer still acknowledges whatever is left.
- Sender (no wire change): window of 4 to 256 messages (starts at 32, slow
  start, back to 32 after a quiet second); resend time = smoothed round trip
  + 4 x its variation + 20 ms (250-2000 ms, 300 ms until measured, doubled
  when the same message times out again); a message is sent again at once
  when a message 3 or more further on was reported in the bitmap; messages in
  the bitmap are not sent again. Sending starts as soon as an acknowledgement
  makes room. Keep at most 256 messages ahead of a gap on the receiving side
  (512 in Reach Out).
- Since build 79 (2026-12-18, no wire change): the round trip is measured
  with the performance counter (milliseconds with fractions; `GetTickCount64`
  moves in ~16 ms steps and gave 0 ms on fast links), and the resend time is
  at least 250 ms (was 60 ms): both PCs handle packets on their main thread,
  which video decoding or gaming mode can hold up, and late acknowledgements
  were taken for losses. The window shrinks at most once per recovery period
  (not again until a message sent after the cut is acknowledged and a round
  trip + resend time has passed): to 1/2 when later messages arrived (a real
  gap), to 3/4 on a timeout alone. Undo: when a resent message is
  acknowledged sooner than half a round trip after the resend, the
  acknowledgement was for the original; the window and threshold from before
  the cut come back (counted as `spurious=` in the `[chan]` log line).
- Free relay (`RELAYSPEED` received and the link goes through the relay): the
  channel paces itself to 3/4 of that speed, because the relay drops what goes
  over it and the screen needs the rest.

## Relay on the same network as a PC: public address by STUN (2026-12-18)

A relay that runs on the same network as a PC (for example at home behind the
same router) sees that PC from a private address such as 192.168.x.x, and
used to hand exactly that to the partner in `PEER`. A partner outside cannot
reach it, so the session always went through the relay.

- Client: Reach Out sends a STUN Binding Request (RFC 5389, no attributes)
  from its own UDP socket to `stun.l.google.com:19302` and
  `stun.cloudflare.com:3478` (names looked up on a thread), every 30 s until
  one answers, then every 5 minutes. It reads XOR-MAPPED-ADDRESS (or
  MAPPED-ADDRESS) and logs "Public address of this PC (STUN): a.b.c.d:port".
  Not while on the TCP fallback.
- `HELLO` gets field 8: `HELLO <id> <localip> <localport> <key> <relay address>
  <unattended> <public ip:port | ->`. A new address is sent at once with an
  extra HELLO. Older relays ignore the field.
- Relay: keeps that address when it is a valid public IPv4 address. When it
  builds `PEER` for a PC it sees from a private address (10/8, 172.16/12,
  192.168/16, 127/8, 169.254/16, 100.64/10) for a partner it sees from a
  public address, it gives the STUN address and port instead (the local
  address field stays as it was). Both on private addresses (same network as
  the relay): unchanged. The relay logs "... is on this server's network:
  ... gets its public address ...".

## NAT type, router port opening and relay-to-direct (2026-12-18)

### NAT type (client, STUN)
Each STUN round asks both servers from the Reach Out socket. Same mapped
address from both = easy NAT (`E`). Same IP, ports differing by a small step
(1..50, either sign) = symmetric with sequential ports (`S<step>:<port>`,
`port` = the mapping the second server saw). Anything else = random (`R`).

### Port opening on the router (client)
A thread opens the Reach Out UDP port on the router: UPnP IGD first (SSDP
M-SEARCH for InternetGatewayDevice:1, then WANIPConnection:2/1 or
WANPPPConnection:1 `AddPortMapping` UDP, external port = local port, lease
3600 s, 725 -> lease 0, 718 -> another port; `GetExternalIPAddress`), else
NAT-PMP (gateway from GetBestRoute, UDP 5351, op 0 + op 1). Renewed every
30 minutes, removed when Reach Out closes. Not used when the router's own
address is private (double NAT). Off with `GPortMapping := False`.

### HELLO field 9 / PEER field 10
`HELLO ... <public ip:port | -> <extra | ->` where extra is
`nat=<E|S<step>:<port>|R>` and/or `open=<ip:port>` joined by `;`. The relay
keeps it when it has only letters, digits and `= : ; . -` (at most 120
characters) and appends it unread to `PEER` as field 10 (`-` = none):
`PEER <ip> <port> <lip> <lport> <key> <id> - <U|T> <extra | ->`.

### Punching with prediction (client)
- `open=` of the partner is one more punch address.
- Partner `S` or `R` and this PC not `S`/`R`: besides the normal addresses,
  every 200 ms punch tick sends `PUNCH` to 40 more ports of the partner's
  public IP: for `S`, relay-seen port + step x k and STUN port + step x k
  (k = 1..1500, nearest first, alternating); for `R`, random ports 1024-65535.
  The partner answers `PUNCHACK` to wherever a `PUNCH` came from (unchanged).

### Relay to direct during a session
A session that started through the relay keeps looking for a direct path
while both PCs are on UDP: every 1 s (first 30 tries), then every 5 s (to 90),
then every 30 s (to 150): `PATHPROBE <n1>` to the partner's addresses (and 40
predicted ports when predicting). The partner answers `PATHOK <n1> <n2>` to
the sender (n2 = its own challenge, `-` when it has none) and remembers that
address. The prober, on a `PATHOK` with its own n1, switches its session to
that address and sends `PATHOK2 <n2>` three times; the partner switches on
`PATHOK2` with its own n2, or when session data arrives from the address it
remembered. Packets through the relay stay accepted for the whole session.
When the direct path is silent for 10 s the session goes through the relay
again and the search starts over. Older Reach Out ignores these commands.
