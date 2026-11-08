# PC Scanner roadmap

Gap analysis: what PC Scanner checks and fixes, compared with the most common 1st / 2nd line IT support
tickets on Windows PCs in UK small and medium offices, and with basic security hygiene (Cyber Essentials style).

**Already covered before this roadmap:** disk, stability (blue screens, shutdowns), drivers, printers, Defender,
Windows Update, battery, network + DNS, time, BitLocker, domain / Entra, system files, audio / camera, performance,
Office / Teams. Package 1 added security settings and Windows support; Package 2 added account and profile, and
network and access; Package 3 added hardware health; Package 4 added OneDrive and files, and search and browser;
Package 5 added system hygiene and extended the Time, Windows Update, Stability and Performance cards.

Columns:
- **Type**: check only, or check + fix.
- **Mode**: *safe* = may run in "Fix all safe issues"; *decision* = own button with a confirmation, never in the batch.
- **Effort**: S / M / L.
- **Priority**: 1 (highest) to 3.

Rules that apply to every package:
- **Privacy:** counts and flags only. No account names, SIDs, passwords, licence keys, hosts-file or profile contents.
- **Security policy fixes stay out of the batch:** fixes that change security policy (UAC, SMBv1, RDP, firewall, accounts, AutoRun) are never in "Fix all safe issues".
- **Plain-language warnings:** every *decision* fix says what could stop working, and whether a restart is needed.

## Status

| Package | Categories | Status |
| --- | --- | --- |
| 1 | Security settings + Windows support and licence | ✅ **Done** (v1.4, commit `9c97a4a`): one permanent limitation, see below |
| 2 | Account and profile + Network and access | ✅ **Done** (v1.5): one permanent limitation, see below |
| 3 | Hardware health | ✅ **Done** (v1.6): one permanent limitation, see below |
| 4 | OneDrive and files + Search and browser | ✅ **Done** (v1.7): sync errors as indirect signs only, see below |
| 5 | System hygiene + additions to Time, Windows Update, Stability, Performance | ✅ **Done** (v1.8): one permanent limitation, see below |
| Small v1 items | Card hints and term tooltips, accepted limitations, Windows Update download cache | ✅ **Done** (v1.9), see below |
| Show details | Startup items, what's using memory, stopped services: full lists in their own window, read-only, names only | ✅ **Done** |
| What's using space | On the disk card: the 10 biggest folders, one level at a time, open in File Explorer. Read-only, generic names in the ticket and the report | ✅ **Done** |

## v1 status: all features done, manual checks left

Every v1 feature is built and no feature work is left. What remains is manual testing in environments the dev PC cannot provide. So far these were only tested with fake data, or not run at all:

- [ ] **Run as Administrator through `Start.bat`, with real fixes.** Include "Clean Windows Update download cache" on a PC where the folder is larger than 1 GB (on the dev PC it is 0.06 GB, so the fix is correctly not offered).
- [ ] **Work PC in a domain or Entra:** domain password expiry, group policy errors, secure channel, MDM, computer certificates.
- [ ] **Windows 10.**
- [ ] **Running from a USB stick.**
- [ ] **Term tooltips with a real mouse:** the tests check that each term has its tooltip, but nobody has pointed at one yet.

After each new Windows release, add its build to `supportDates`: until then a build newer than every listed one shows as an Insider build, as happened with 26H2 (build 26300, added after v1.9, together with 26H1, build 28000).

## Prerequisite for Packages 2 and 4: read the signed-in user, not the administrator ✅ Done (Package 2)

PC Scanner runs elevated. Elevation can use a different administrator account. In that case HKCU, mapped
drives, OneDrive, proxy settings, the default browser and the keyboard layout are read for that
administrator, not for the person at the screen.

- **Helper:** `Get-SignedInUser` in `Fix.Run.ps1`: the owner of `explorer.exe` (this Windows session first, asked
  for its SID only), else `Win32_ComputerSystem.UserName` → SID, else the account PC Scanner runs as; the hive is
  `HKU\<SID>` (or `HKCU:` for the fallback). `Get-UserRegValue` reads one value from it. The fixes call it again
  right before they change anything.
- **Privacy:** the SID stays in the background worker; collectors return only `Source` (explorer / console /
  process) and `OtherUser`. `Hide-UserSid` / `Hide-SidText` replace any SID in error messages, logs, cards, the
  HTML report and "Copy for ticket" with `<user>`. The user name is never read.
- **Used by:** proxy, mapped drives, temporary profile (Package 2), and AutoPlay, the screen saver and per-user
  installed programs of the Security card (moved over from HKCU).
- **Moved in Package 4:** Office / Teams (their hive and AppData), OneDrive, the default browser and the browser cache.
  Per-user folders come from `Get-UserShellFolder` (their `User Shell Folders`, `%USERPROFILE%` = their profile from
  ProfileList); programs that must run as the user (OneDrive) start through `Start-AsSignedInUser`. Only the saved
  Office sign-ins (`cmdkey`) stay with the account PC Scanner runs as: they are not counted for another account.

---

## Package 1 (priority 1): Security settings + Windows support and licence ✅ Done

Mostly short read-only checks that map directly to Cyber Essentials ("secure configuration",
"supported software").

### Changes requested for Package 1 (all implemented)

1. **Firewall fix:** "Turn on Windows Firewall" needs a decision and is never in the batch, because it can break RDP, network printers or business apps. If a third-party firewall is active, the card is Info only. If a group policy switches the firewall off, the card is a Warning with no fix.
2. **Lockout check for built-in Administrator / Guest:** the fix is offered only when another enabled local administrator exists, or the PC is domain / Entra joined with directory admins in the Administrators group. It is never offered for the account in use: the one signed in at the screen, or the one PC Scanner runs as. Otherwise the card explains why. The same check (`Get-BuiltinAccountBlock` in `Fix.Run.ps1`) runs again right before the change.
3. **Windows support dates:** they live in `thresholds.json` → `supportDates`, each with a `source`. An Insider / preview build shows Info "Insider build - support follows the Insider programme", never "out of support". That applies to a PC enrolled in the Insider programme, or to a build newer than every build listed. Build 26300 was once such a build on the dev PC; it became the normal 26H2 release on 2026-09-29 and is now listed, so a new release needs its own entry quickly.
4. **All security fixes need a decision:** UAC, SMBv1, RDP / NLA, AutoAdminLogon, accounts and AutoRun. Each one:
   - has medium risk;
   - warns in plain language what could stop working;
   - is marked when it needs a restart (UAC on, SMBv1 off);
   - is never in the batch, because the whole `security` category is on the batch never-list;
   - shows in Quick tools only when the last scan offers it.
5. **Privacy:** counts and flags only, with no account names, password values or licence keys:
   - accounts are identified by RID only;
   - SIDs stay in the background worker;
   - for the auto sign-in password, only the value *names* are listed;
   - activation is read as a status number plus channel.
6. **Home / Work profile:** on a Home PC the Cyber Essentials-only cards are Info instead of Warning:
   - screen lock;
   - remote-access tools;
   - AutoRun / AutoPlay;
   - administrator for daily work.

### Security settings

| Item | Why it matters | Type | Mode | Effort | Prio | Status |
|---|---|---|---|---|---|---|
| Windows Firewall profiles (Domain / Private / Public) | A switched-off firewall exposes the PC to the whole local network. | check + fix (`Set-NetFirewallProfile -Enabled True`) | decision; Info if a third-party firewall is active | S | 1 | ✅ |
| UAC level | Without UAC any program gets admin rights without a prompt (`EnableLUA=0` = Critical, `ConsentPromptBehaviorAdmin=0` = Warning). | check + fix | decision (restart for UAC on) | S | 1 | ✅ |
| SMBv1 | The legacy protocol WannaCry and NotPetya spread through. | check + fix (`Disable-WindowsOptionalFeature SMB1Protocol`) | decision (old NAS / scanners may stop working, restart) | S | 1 | ✅ |
| RDP on / without NLA | Open RDP without NLA is a common ransomware entry point. | check + fix (require NLA) | decision; RDP itself is never switched off | S | 1 | ✅ |
| Automatic sign-in (AutoAdminLogon) | The password sits in the registry as plain text; only its presence is checked. | check + fix (remove auto sign-in) | decision | S | 1 | ✅ |
| Guest and built-in Administrator enabled | Cyber Essentials requires unused accounts to be disabled. | check + fix (`Disable-LocalUser`) | decision + lockout check | S | 1 | ✅ |
| Local administrators / admin for daily work | A standard user with admin rights breaks CE; counts and "current user is admin" only. | check only | - | S | 1 | ✅ |
| Accounts without a password | A local account with a blank password is a direct hole. | check only | - | S | 2 | 🚫 Accepted limitation (not to be built): `PasswordRequired=False` does not prove a blank password, and there is no reliable read-only test |
| AutoRun / AutoPlay | CE explicitly requires auto-run from removable media to be off. | check + fix | decision | S | 2 | ✅ |
| Lock after inactivity | An unlocked office PC is open to anyone walking by. | check only + "Open lock screen settings" tool | - | S | 2 | ✅ (also counts sleep with sign-in on wake-up) |
| Remote-access tools (AnyDesk, TeamViewer, ScreenConnect, ...) | Often installed by "tech support" scammers; on a Work PC without IT's knowledge = Warning. | check only | - | S | 2 | ✅ (list in `Security.ps1`) |

### Windows support and licence

| Item | Why it matters | Type | Mode | Effort | Prio | Status |
|---|---|---|---|---|---|---|
| Windows version out of support | Windows 10 gets no updates after 2025-10-14 (without ESU); Windows 11 24H2 Home / Pro ends 2026-10-13. An automatic CE fail. | check only | - | S | 1 | ✅ |
| Windows activation | Unactivated Windows means watermarks, restrictions and licensing questions (key never read). | check only | - | S | 1 | ✅ |
| TPM 2.0 and Secure Boot | Needed for Windows 11 and proper BitLocker; Secure Boot stops bootkits. | check only | - | S | 1 | ✅ |
| Windows 10 → Windows 11 readiness | Answers "replace the PC or upgrade it?" (TPM, Secure Boot, RAM, disk; CPU not checked). | check only | - | M | 1 | ✅ |
| Office out of support | Office 2016 / 2019 lost support in October 2025, and Office 2021 in October 2026. | check only | - | S | 1 | ✅ |
| Windows Update limit for a Work PC | CE wants critical updates within 14 days; the current limit is 40 / 70 days. | threshold change | - | S | 2 | ✅ In Package 5 (Windows Update card) |

---

## Package 2 (priority 1-2): Account and profile + Network and access ✅ Done

The most frequent 1st line tickets: "I signed in and my desktop is empty", "drive S: won't open",
"the internet works but this site doesn't". Built on the signed-in-user helper (see the prerequisite).
Two new categories: **Account and profile** (`account`) and **Network and access** (`access`, its cards sit next
to the Network cards).

### Changes requested for Package 2 (all implemented)

1. **Signed-in-user helper first:** the owner of `explorer.exe` → SID → `HKU\<SID>`, used for mapped drives, the
   proxy and every per-user setting. The SID and the user name are never shown in the UI, logs, reports or
   "Copy for ticket" (SID filter in `Write-Log`, grey cards, `Protect-ReportText`).
2. **Temporary profile:** check plus plain-language instructions only. PC Scanner never repairs the ProfileList
   registry itself; no fix is offered for any temporary-profile card (a test checks this).
3. **All network fixes need a decision, none is in "Fix all safe issues":** proxy reset (WinHTTP and the user's),
   reconnect mapped drives and Public → Private are in category `access`, which is on the batch never-list;
   the Winsock / TCP-IP reset is on the never-list by id, needs a restart and may drop the network. Its warning
   says that the network drops now and a restart is needed.
4. **hosts file and DNS:** counts and flags only, never the entries or addresses (tests check that no IP address
   reaches a card).
5. **Domain password expiry:** only on a domain member, for a domain account, while a domain controller answers
   (no card otherwise); whole days only, never the date or the account name.
6. **Home / Work profile as before:** a proxy that answers is Info on a Work PC and a Warning on a Home PC; a
   Public network is a Warning on a Work PC and Info at home; public DNS set by hand on a domain PC is a Warning
   on a Work PC only; the password expiry is Info on a Home PC.

### Account and profile

| Item | Why it matters | Type | Mode | Effort | Prio | Status |
|---|---|---|---|---|---|---|
| Temporary (TEMP) profile | The user sees an empty desktop and loses everything saved at sign-out. Signs: a `.bak` key in ProfileList, User Profile Service events 1511 / 1515. | check + instructions (automatic registry repair is too risky) | - | M | 1 | ✅ (also Win32_UserProfile status; other accounts = Info) |
| Domain password expiring soon | A common cause of "VPN won't connect" or "Outlook keeps asking for my password". Days only. | check only (needs a domain controller) | - | M | 2 | ✅ (`msDS-UserPasswordExpiryTimeComputed`: fine-grained policies included) |
| Profile size / number of old profiles | Old profiles on shared PCs take tens of GB. | check only (sizes only, no names) | - | S | 3 | ✅ (not used for 90 days; size measured within 5 s, else "at least") |
| Windows Hello / PIN broken | Frequent "PIN unavailable" ticket; the fix is resetting the NGC folder. | check + fix | decision | M | 3 | 🚫 Accepted limitation (not to be built): no reliable read-only sign (the NGC folder is readable by SYSTEM only, the Hello events are not specific), and the reset deletes the PINs of every user on the PC |

### Network and access (extends the Network card)

| Item | Why it matters | Type | Mode | Effort | Prio | Status |
|---|---|---|---|---|---|---|
| Proxy (WinHTTP + user WinINET / PAC) | A leftover or malicious proxy breaks the internet, Office and updates. | check + fix (`netsh winhttp reset proxy`) | decision | S | 1 | ✅ (does the proxy answer; user proxy off as a second fix; never when a group policy sets it) |
| Mapped drives disconnected / unreachable | The most common office ticket: "drive S: is missing". Needs the prerequisite helper. | check + fix (reconnect) | decision | M | 1 | ✅ (server answers? letter taken by a USB stick? Reconnect = open in File Explorer as the user) |
| Network profile Public instead of Private / Domain | Shares and printers are invisible, and the firewall blocks access. | check + fix (`Set-NetConnectionProfile`) | decision | S | 2 | ✅ (you tick the network) |
| Modified hosts file | Malware or old entries redirect websites. Count of non-comment lines only. | check only | - | S | 2 | ✅ (also Microsoft / security sites and a moved hosts file, `DataBasePath`) |
| Manually set or unusual DNS server | DNS hijacking or leftovers from an old network. | check only | - | S | 2 | ✅ (IPv4; local / well-known public / other) |
| VPN adapters and their state | "Remote doesn't work": is there a VPN client, is it connected, did it break the routes. | check only | - | M | 2 | ✅ (connected, address, full tunnel; product list in `Access.Collect.ps1`) |
| Winsock / TCP-IP reset | The classic 2nd line fix when everything looks fine but the network doesn't work. | fix only | decision (restart) | S | 2 | ✅ (on the Network cards and always in Quick tools) |

---

## Package 3 (priority 2): Hardware health ✅ Done

A new category **Hardware health** (`hardware`). It extends the Stability check: the same event-log reader
(`Read-SystemEvents` in `Stability.Collect.ps1`, loaded before `Hardware.Collect.ps1`) and the same period
(`stability.periodDays`, 30 days). Limits in `thresholds.json` → `hardware`, each with a reason.

### Changes requested for Package 3 (all implemented)

1. **Read-only:** every card only reads. The one action, "Schedule memory test", opens Windows Memory Diagnostic
   (`mdsched.exe`), where the user chooses "Restart now" or "next start"; it needs your decision, warns that the PC
   restarts, and PC Scanner restarts nothing itself.
2. **Nothing in "Fix all safe issues":** the `hardware` category is on the batch never-list and `memoryTest` is on the
   never-list by id. The other tools on hardware cards (Device Manager, Reliability Monitor) only open Windows tools.
3. **No temperatures:** WMI thermal zones are missing or wrong on most PCs, so the card shows the throttling signal
   (Kernel-Processor-Power 37 and the CPU clock under load) and says why temperatures are not shown.
4. **Privacy:** device names, counts, disk numbers and drive letters only; no serial numbers (BIOS, monitors), device
   IDs or volume GUIDs (tests check this).
5. **Learned on the dev PC:** Ntfs 98 is mostly "volume is healthy" (information), so disk events are read at levels
   error / warning only. Kernel-Processor-Power 37 is written at every start-up, once per logical processor, with the
   seconds since the previous report: events written together are one report, and only reports of 10 min or longer
   count (`hardware.throttleEventSeconds`).

| Item | Why it matters | Type | Mode | Effort | Prio | Status |
|---|---|---|---|---|---|---|
| WHEA hardware errors | The earliest sign of a dying CPU, RAM or PCIe device, before BSOD 0x124 (WHEA-Logger 17 / 18 / 19 / 47). | check only | - | S | 1 | ✅ (fatal or in the last 7 days = Critical) |
| Disk errors in the event log | Disk 7 / 11 / 51 / 153 and Ntfs 55 / 98 appear before SMART reports "not OK". | check only | - | S | 1 | ✅ (10+, or a serious one in 7 days = Critical; disk number / drive letter) |
| Memory diagnostic results / memory errors | Faulty RAM looks like "random" program crashes. | check + run `mdsched` | decision (restart) | S | 2 | ✅ (WHEA 47 since the last test = Warning) |
| Overheating and thermal throttling | "Laptop is slow and noisy": a clogged fan (Kernel-Processor-Power 37, CPU below base clock). WMI temperatures are unreliable, so don't promise them. | check only | - | M | 2 | ✅ (long firmware limits; clock under load, Info on battery) |
| BIOS / UEFI age | A BIOS older than 3 years means unpatched vulnerabilities and dock problems. | check only (Info / Warning) | - | S | 3 | ✅ (Warning on a Work PC, Info on a Home PC) |
| Display: "Microsoft Basic Display Adapter", monitors | A missing graphics driver explains "second monitor doesn't work" and "everything is blurry". | check only | - | S | 2 | ✅ (found by its driver service, so in any Windows language) |
| USB / dock errors | USB device not recognised, power surge, USB selective suspend. | check only | - | M | 3 | ✅ partly: USB devices with a Device Manager error. 🚫 Accepted limitation (not to be built): USB power-surge notifications and selective suspend (no reliable read-only sign) |

---

## Package 4 (priority 2): OneDrive and files + Search and browser ✅ Done

Two new categories: **OneDrive and files** (`onedrive`) and **Search and browser** (`search`). Everything is read for
the user signed in at the screen (see the prerequisite), and Office / Teams moved to the same helper. Limits in
`thresholds.json` → `onedrive`, `search`, `browser`, each with a reason.

### Changes requested for Package 4 (all implemented)

1. **Signed-in user:** OneDrive, Known Folder Move, the default browser, the browser cache and Office / Teams are read
   for the person at the screen (`Get-SignedInUser`, `Get-UserShellFolder`), not for the administrator; OneDrive is
   closed and started as that person (`Start-AsSignedInUser`, through Explorer when elevated).
2. **Sync errors:** OneDrive has no official API, so only indirect signs are read (running for the user, a sync folder
   that is gone, conflict copies `<name>-<PC name>`, paths of 400+ characters, a 5 s folder walk that never follows a
   junction), and every sync card says these signs are indirect.
3. **Known Folder Move off = Warning on a Work PC** (Info on a Home PC, Info when IT blocks it with `KFMBlockOptIn`).
4. **All fixes need a decision, none is in "Fix all safe issues":** both categories are on the batch never-list, no
   fix has `-BatchSafe`. Restart OneDrive is low risk; reset is medium and warns about the full re-sync; rebuilding the
   index warns that search is incomplete for hours; the browser cache is cleared only while the browser is closed
   (PC Scanner never closes it, a running browser is not ticked and is skipped), after the confirmation.
5. **Privacy:** no file names, paths with the user name, account e-mails or URLs in the UI, logs, reports or "Copy
   for ticket": account kinds, flags, counts and sizes only; error messages lose paths and SIDs (`Hide-UserText`);
   the search index is asked one yes / no question. Tests check this in both languages.
6. **Learned on the dev PC:** every folder and file inside OneDrive is a reparse point (cloud placeholder), so the walk
   skips only real links (junction / symbolic link type), not reparse points; Edge keeps running in the background
   (startup boost), so the card and the choice dialog say "running now: close it first"; a `Business1` key can exist
   without a sync folder (not signed in), so "signed in" means the account has a `UserFolder`.

| Item | Why it matters | Type | Mode | Effort | Prio | Status |
|---|---|---|---|---|---|---|
| OneDrive: running, signed in, business account | "My files don't sync" is one of the most common Microsoft 365 tickets. | check only | - | M | 1 | ✅ (also off by policy; Work PC with only a personal account = Info) |
| Known Folder Move (Desktop / Documents in OneDrive) | Without KFM, desktop files have no backup. Warning on a Work PC. | check only | - | S | 1 | ✅ |
| OneDrive sync errors | No official API, only indirect signs: state, conflict files, paths too long. | check only | - | L | 2 | ✅ indirect signs only (the card says so). ⏭ Not possible read-only: OneDrive's own error list |
| Restart / reset OneDrive | Restart is safe; `/reset` needs a decision (full re-sync). Start without admin rights via the existing Explorer launcher. | fix | decision (both; never in the batch) | M | 2 | ✅ (`/shutdown` + `/background`; `/reset`, started again if needed) |
| Windows Search index (WSearch) | "Outlook search finds nothing" is a very frequent ticket. | check + fix (rebuild index) | decision | M | 2 | ✅ (service, errors, index size, Outlook mail in the index, `PreventIndexingOutlook`) |
| Browser: default browser, Edge / Chrome cache size | A large or corrupt cache causes "site won't open" and "SharePoint shows an error". | check + clear cache (only while the browser is closed) | decision | M | 3 | ✅ (Cache, Code Cache, GPUCache of every profile; cookies, passwords and history never touched) |

---

## Package 5 (priority 2-3): System hygiene ✅ Done

One new category, **System hygiene** (`hygiene`), and additions to existing cards: Time (`time-3-zone`, `time-4-keyboard`),
Windows Update (`wu-4-failed`, the Work PC limit), Stability (`stab-4-crashes`), Performance (`perf-8-faststartup`, a
note on the uptime card). Limits in `thresholds.json` → `updates`, `stability`, `hygiene`, each with a reason.

### Changes requested for Package 5 (all implemented)

1. **Signed-in user:** the region and keyboard layouts are read for the person at the screen (`Get-SignedInUser`).
2. **Fixes need a decision, none is in "Fix all safe issues":** `hygiene` is on the batch never-list and
   `turnOffFastStartup` is on the never-list by id. Fast Startup is offered on its Info card only (not when a group
   policy sets it); services are ticked one by one, nothing ticked first, and checked again right before the start.
3. **Privacy:** counts, names and codes only. No certificate subject, issuer, thumbprint or key, no account or path of a
   service, no event message, no user name (tests check this in both languages).

### Learned on the dev PC

- **Fast Startup can be "on" without working:** `HiberbootEnabled = 1` with `HibernateEnabled = 0`. That is an OK card
  and no fix: the uptime is reliable there.
- **Event 20 is mostly Microsoft Store apps:** 50 events in 30 days, nearly all `0x80073D02` (the app was open). Store
  apps and Defender updates are left out; one real failure stayed. The code is a negative number in the event, shown as hex.
- **`KB5007651` (Windows Security platform)** arrives almost daily and hid the real last update on the newest-install
  card (it showed "today" instead of two days ago): it is now left out, like the other Defender updates.
- **Windows Error Reporting 1001 is not a crash count:** 13 events in 7 days, all `WindowsServicingFailureInfo`. Only
  provider `Application Error` is read, and only entries with an `.exe` name count.
- **Some automatic services stop by themselves** with exit code 0 (Google updater, Intel TPM provisioning). Delayed and
  trigger-start filtering alone gave a permanent Warning, so they are on a short list in `Hygiene.Collect.ps1`.
- **The Work PC limit counts from the release:** "14 days since the last install" would flag every fully patched PC for
  half of each month, because updates come monthly. It is a Warning when the second Tuesday is more than 14 days ago
  and nothing was installed since.
- **Entra's `MS-Organization-*` certificates** last one day and renew by themselves, so they are not counted, like
  self-signed ones, those without client authentication and those already renewed. These rules could not be checked
  against a real corporate certificate here (this PC has none).

| Item | Why it matters | Type | Mode | Effort | Prio | Status |
|---|---|---|---|---|---|---|
| Windows Update limit for a Work PC (from Package 1) | CE: critical updates within 14 days. A separate Work PC limit in `thresholds.json`. | threshold change | - | S | 2 | ✅ (`updates.workPatchDays`, counted from the release) |
| Time zone and keyboard layout (UK) | A US layout swaps `@` and `"`, a classic UK ticket; a wrong time zone shifts calendar meetings. | check only (Info) | - | S | 2 | ✅ (zone judged for UK, Ireland, Ukraine) |
| Fast Startup | "Shut down" doesn't reset the system, so uptime is misleading (affects the restart check) and drivers misbehave. | check + fix | decision | S | 2 | ✅ (hibernation stays as it is) |
| Failed updates (WindowsUpdateClient 20) and error codes | "Update is stuck": an addition to the Windows Update card. | check only | - | S | 2 | ✅ (not installed since = Warning, installed later = Info) |
| Automatic services that are stopped | Catches broken services, e.g. VPN or antivirus agents. Exclude trigger-start and delayed services. | check + start service | decision | M | 2 | ✅ (also self-stopping ones excluded) |
| Program crashes (Application Error 1000, top 5 over 7 days) | Shows what crashes before you even talk to the user. | check only | - | S | 2 | ✅ (one program 5+ times = Warning, otherwise Info) |
| Group policy errors (GroupPolicy 1129 / 1055 / 1058) | GPOs not applied, so drives and printers don't map (Work PC). | check only | - | S | 3 | ✅ (Info; counts and event IDs) |
| Intune / MDM: enrolled, last sync | For Entra PCs: "policies don't arrive". Partly in `dsregcmd`. | check only | - | M | 3 | ✅ partly: MDM address set or not. 🚫 Accepted limitation (not to be built): last sync (`dsregcmd` does not show it) |
| Expiring computer certificates | Corporate Wi-Fi (802.1X) and VPN stop working suddenly. | check only | - | M | 3 | ✅ (30 days; recently expired too) |

---

## Small v1 items ✅ Done (v1.9)

| Item | Status |
|---|---|
| "Why it matters" and "What to do next" line on every result card (`whyLine`, `next`; 306 cards, both languages) | ✅ Always visible on problem and "could not check" cards, when expanded on OK and Info cards. The longer `why` text stays under "More detail" |
| Plain-language tooltips for technical terms (`glossary`, both languages) | ✅ Dotted underline on the first mention in each text of a card |
| Carried-over items accepted as permanent limitations: MDM last sync, accounts without a password, Windows Hello / PIN, USB power surge / selective suspend | ✅ In README, Known limitations, with the reason. Not to be built |
| "Clean Windows Update download cache" | ✅ Already built, checked against the request: above 1 GB only, not while a restart is waiting, stops `wuauserv` + `bits`, empties `SoftwareDistribution\Download`, starts both again; needs your decision, never in the batch |

---

## Recommended order

1. ~~**Package 1: Security + Windows support.**~~ ✅ Done.
2. ~~**Package 2: Profile + Network.**~~ ✅ Done.
3. ~~**Package 3: Hardware.**~~ ✅ Done.
4. ~~**Package 4: OneDrive / Search / Browser.**~~ ✅ Done.
5. ~~**Package 5: System hygiene.**~~ ✅ Done. All five packages are built.
