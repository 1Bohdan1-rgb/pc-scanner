# PC Scanner

**Діагностика та безпечний ремонт Windows** · *Windows diagnostics and safe repair*

© 2026 Bohdan Zvarych. All rights reserved. · [Українською](#українською) · [In English](#in-english)

---

## Українською

### Що це

**PC Scanner — діагностика та безпечний ремонт Windows.** Програма перевіряє ПК, пояснює простою мовою, що не так і чому це важливо, і пропонує безпечні виправлення. Працює на Windows 10 і 11, нічого не встановлює і запускається навіть із флешки.

### Можливості

- **23 перевірки:** диск, стабільність, здоров'я обладнання, драйвери, принтери, продуктивність, звук і камера, Office, OneDrive, пошук і браузер, налаштування безпеки, підтримка Windows і ліцензія, Defender, оновлення Windows, батарея, мережа, мережевий доступ, час, шифрування, домен / Entra, обліковий запис і профіль, гігієна системи, системні файли.
- **Оцінка здоров'я ПК:** одне число зверху, а під ним картки «OK / Попередження / Критично».
- **Пояснення простою мовою:** на кожній картці — чому це важливо й що робити далі. Технічні терміни мають підказку, а точну команду перевірки видно, щоб ви могли перевірити самі.
- **Безпечні виправлення:**
  - перед першим виправленням створюється точка відновлення;
  - кнопка «Скасувати зміни» повертає систему до неї;
  - кожне виправлення має підтвердження, точну команду й повторну перевірку після нього;
  - «Виправити все безпечне» — одним планом, з якого можна прибрати будь-що.
- **«Що займає місце»:** найбільші папки диска, з переходом усередину, у фоні, без видалення.

### Як користуватись

1. **Завантажте** архів PC Scanner (сторінка Releases на GitHub).
2. **Розпакуйте** його в будь-яку папку або на флешку.
3. **Запустіть** «Запустити PC Scanner.bat» і погодьтеся на запит прав адміністратора.

Якщо Windows попередить («Windows захистив ваш ПК»), натисніть **«Докладніше»** → **«Усе одно запустити»**. Так Windows реагує на будь-який новий непідписаний файл з інтернету. Якщо відмовитися від прав адміністратора, PC Scanner відкриється в режимі «Лише перегляд»: перевіряє, але нічого не змінює.

### Для розробників

- **Стек:** Windows PowerShell 5.1 + WPF (XAML), без зовнішніх модулів і без .exe. Тести — Pester 3.4, вбудований у Windows.
- **Запуск із коду:**
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -STA -File src\PCScanner.ps1
  ```
  або `Start.bat /debug` (видима консоль), `Start.bat /demo` (демо-дані). Тести: `RunTests.bat`.
- Будова коду — у розділі [Code layout](#code-layout) нижче.

### Безпека

- **Код відкритий для перегляду:** кожен може прочитати, що саме програма робить на ПК. Ліцензія дозволяє читати й запускати код, але не копіювати чи поширювати його (див. «Ліцензія»).
- **Нічого без згоди:** сканування лише читає. Виправлення запускається тільки після вашого підтвердження, з точною командою на екрані, і лише з дозволеного списку.
- **Оборотність:** перед першою зміною створюється точка відновлення, а «Скасувати зміни» повертає до неї. Особисті файли не видаляються ніколи.
- **Приватність:** паролі, ключі BitLocker, адреси e-mail та ідентифікатори пристроїв не читаються. Даних про ПК програма нікуди не надсилає. Мережу вона використовує лише для перевірки мережі (пінг, DNS) і для одного запиту до GitHub про нову версію.

### Автор

**Bohdan Zvarych** · GitHub: [github.com/1Bohdan1-rgb](https://github.com/1Bohdan1-rgb)

### Ліцензія

© 2026 Bohdan Zvarych. **All rights reserved** — усі права захищено. Код можна переглядати, але не копіювати, змінювати, поширювати чи використовувати комерційно без дозволу автора. Умови — у файлі [LICENSE](LICENSE).

---

## In English

### What it is

**PC Scanner — Windows diagnostics and safe repair.** It checks the PC, explains in plain language what is wrong and why it matters, and offers safe fixes. Windows 10 and 11; nothing to install, and it runs from a USB stick too.

### Features

- **23 checks:** disk, stability, hardware health, drivers, printers, performance, audio and camera, Office, OneDrive, search and browser, security settings, Windows support and licence, Defender, Windows Update, battery, network, network access, time, encryption, domain / Entra, account and profile, system hygiene, system files.
- **A health score** for the PC: one number at the top, and the OK / Warning / Critical cards under it.
- **Plain-language explanations:** every card says why it matters and what to do next. Technical terms have a tooltip, and the exact read-only command is shown, so you can check it yourself.
- **Safe fixes:**
  - a restore point is made before the first fix;
  - **Undo changes** goes back to it;
  - each fix has a confirmation, its exact command and a re-check afterwards;
  - **Fix all safe issues** runs one plan you can untick anything from.
- **What's using space:** the biggest folders of a drive, one level at a time, in the background, with no delete.

### How to use it

1. **Download** the PC Scanner ZIP (the Releases page on GitHub).
2. **Extract** it to any folder, or to a USB stick.
3. **Run** "Запустити PC Scanner.bat" and accept the Administrator prompt.

If Windows warns you ("Windows protected your PC"), click **More info** → **Run anyway**. Windows does this for any new unsigned file from the internet. If you decline the Administrator prompt, PC Scanner opens in **View only** mode: it scans, but changes nothing.

### For developers

- **Stack:** Windows PowerShell 5.1 + WPF (XAML), no external modules, no .exe. Tests: Pester 3.4, part of Windows.
- **Run from the code:**
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -STA -File src\PCScanner.ps1
  ```
  or `Start.bat /debug` (visible console), `Start.bat /demo` (sample data). Tests: `RunTests.bat`.
- The code layout is in [Code layout](#code-layout) below.

### Security

- **Source available:** anyone can read exactly what it does on a PC. The licence lets you read and run the code, not copy or distribute it (see Licence).
- **Nothing without your consent:** a scan only reads. A fix runs only after you confirm it, with its exact command on screen, and only from a fixed list.
- **Reversible:** a restore point before the first change, and **Undo changes** goes back to it. Personal files are never deleted.
- **Privacy:** passwords, BitLocker keys, e-mail addresses and device IDs are never read. No data about the PC is sent anywhere. The network is used only to test the network (ping, DNS) and for one request to GitHub for a newer version.

### Author

**Bohdan Zvarych** · GitHub: [github.com/1Bohdan1-rgb](https://github.com/1Bohdan1-rgb)

### Licence

© 2026 Bohdan Zvarych. **All rights reserved.** The code may be viewed, but not copied, modified, distributed or used commercially without the author's permission. The terms are in [LICENSE](LICENSE).

---

# Detailed reference (English)

## Where it writes

What is written, and where:

| What | Where | Notes |
| --- | --- | --- |
| Logs | `logs\` next to `Start.bat` | `pcscanner-*.log`, `actions-*.log` (one line per fix), `output\` (full fix output) |
| HTML reports, battery reports | `reports\` next to `Start.bat` | created only when you ask for them |
| Settings | `settings.json` next to `Start.bat` | language and PC profile |
| Startup changes | `startup-changes.json` next to `Start.bat` | startup programs PC Scanner switched off, per PC, for "Enable again" |

Run from this PC's own disk (not a USB stick), the first start also puts a **PC Scanner** shortcut on the desktop, once (`src/setup/DesktopShortcut.ps1`); a deleted shortcut is not made again. At start PC Scanner asks GitHub once whether there is a newer version, and shows a banner only if there is (`src/update/Update.ps1`); nothing is downloaded until you press **Update**.

Nothing else is written to the PC, apart from what Windows itself writes while a fix runs (restore point, CBS log). On a read-only stick the tool still runs; it just cannot save logs, settings or reports.

Options:
- `Start.bat /debug` runs in the visible console and keeps it open.
- `Start.bat /demo` shows sample data, for screenshots.
- If Windows blocked the files after a ZIP download: ZIP > Properties > **Unblock**, before extracting.

## What it checks

Every card shows the exact read-only command, so you can check it yourself. All limits are in `src/config/thresholds.json`: one value per limit, each with a description and the reason for that number.

Every card also has a one-line **Why it matters** and **What to do next**: always visible on a problem or "could not check" card, and when expanded on an OK or Info card. Technical terms (SMBv1, DNS, UAC, ...) have a dotted underline: point at one for a plain-language tooltip. The HTML report and "Copy for ticket" stay as they were.

| Check | What is looked at | Problem when |
| --- | --- | --- |
| Disk | free space on real data drives, disk health, SSD wear and temperature | < 10 GB free = Critical; < 25 GB or < 10 % = Warning; health not OK; > 80 % wear or > 70 °C. Recovery, EFI, virtual and cloud drives (Google Drive, RAM disk, VHD) and partitions < 8 GB are shown as Info only |
| Stability | blue screens, unexpected shutdowns, crash dumps (last 30 days), program crashes (Application Error 1000 / 1001, top 5 in 7 days) | a blue screen in the last 7 days or 2+ in 30 days = Critical; 1 older = Warning; 3+ shutdowns = Warning; one program crashing 5+ times = Warning, fewer = Info |
| Hardware health | WHEA hardware errors (WHEA-Logger 17 / 18 / 19 / 47), disk errors in the event log (disk 7 / 11 / 51 / 153, Ntfs 55 / 98; errors and warnings only), last Windows Memory Diagnostic result, CPU throttling (Kernel-Processor-Power 37 + the CPU clock under load now), BIOS / UEFI age, graphics driver and monitors, USB devices with an error (last 30 days, like Stability) | a fatal WHEA error or any in the last 7 days = Critical, older corrected ones = Warning; 10+ disk errors, or a bad block / paging error / file system damage in the last 7 days = Critical, others = Warning; memory test found errors = Critical, WHEA memory errors since the last test = Warning, no test = Info; a firmware CPU limit of 10 min or longer, or the CPU below 80 % of its base clock at 50 %+ load on mains power = Warning (on battery = Info; short limits at start-up are normal); BIOS 3+ years old = Warning on a Work PC, Info on a Home PC; Microsoft Basic Display Adapter (no graphics driver) or a graphics adapter / monitor / USB device with an error = Warning. **No temperatures:** Windows cannot read them reliably |
| Drivers | devices with a Device Manager error code | display / disk / network device = Critical, others = Warning |
| Printers | Print Spooler, printers, print queue (built-in PDF / XPS / OneNote / Fax printers do not count) | spooler stopped with real printers; default printer offline or with an error; a job with an error or older than 60 min |
| Defender | real-time protection, signatures, last quick scan, threats (another antivirus = OK) | protection off; signatures > 7 / 14 days; no quick scan for 30 days |
| Windows Update | last installed update, pending restart, service, failed updates with their error code (WindowsUpdateClient 20, last 30 days; Microsoft Store apps and Defender updates are not counted) | > 40 / 70 days; Work PC: the monthly update came out more than 14 days ago and nothing was installed since = Warning; restart waiting; service disabled; a failed update not installed since = Warning, all installed later = Info |
| Battery | health (full charge vs design capacity) | < 70 % = Warning, < 50 % = Critical. A UPS on a desktop is shown as Info |
| Network + DNS | adapter, IP, router, internet, DNS, Wi-Fi signal | APIPA / no gateway, no internet, > 15 % loss or > 150 ms, DNS broken, Wi-Fi < 40 %. If ping is blocked but the internet works, the card says so (OK) |
| Time and keyboard | clock offset (a domain PC is compared with its domain, others with time.windows.com), Windows Time service, time zone against the region, keyboard layouts (the user at the screen) | > 60 s = Warning, > 300 s = Critical; time zone that does not fit the region (UK, Ireland, Ukraine only) = Info; a US layout in use on a UK PC (swaps `@` and `"`) = Info |
| Encryption | BitLocker / Device encryption on the Windows drive | Work PC: laptop not encrypted = Warning, protection suspended = Critical, waiting for activation / paused = Warning |
| Domain / Entra | join state and organisation name only | secure channel to the domain broken = Critical (not checked when no domain controller is reachable) |
| System files (Full scan) | Windows component store state (seconds, read-only) | Repairable = Warning, not repairable = Critical |
| Audio, camera and microphone | Windows Audio + Audio Endpoint Builder services, playback / recording devices (default, volume, mute), cameras (Camera / Image devices), camera / microphone privacy switches | a service stopped = Critical; no default speaker, muted / volume 0, no active microphone, camera disabled or with a driver error, access switched off (device, apps, desktop apps or company policy) = Warning; no camera / no microphone = Info |
| Performance | uptime, memory (+ top 5 programs), CPU over 5 s (+ top 5), startup programs (Run keys, Startup folders, Task Manager on/off state, Store apps), power plan, page file, temp folder size, Fast Startup | no restart for > 7 days; memory > 85 % / > 95 %; CPU > 85 %; > 25 startup programs (Store apps count); page file off or < 2 GB with ≤ 8 GB RAM. Power saver on a plugged-in laptop and the temp size = Info. Fast Startup on = Info, and the uptime card says the number can be misleading (switched on without hibernation = OK: it cannot work). Names only, never command lines or paths |
| Security settings | Windows Firewall profiles (and other firewalls in Windows Security), UAC, SMBv1, Remote Desktop + NLA, automatic sign-in, built-in Administrator / Guest, administrator for daily work, AutoRun / AutoPlay, lock after inactivity (inactivity limit, password-protected screen saver, sleep with sign-in on wake-up), remote-access programs (AnyDesk, TeamViewer, ScreenConnect, …) | firewall off for a profile = Warning, all off = Critical (another active firewall = Info; off by group policy = Warning, no fix); UAC off = Critical, never asks = Warning; SMBv1 server = Critical, client = Warning; RDP without NLA = Warning (with NLA = Info); auto sign-in with a stored password = Critical, without = Warning; built-in Administrator / Guest enabled = Warning. Cyber Essentials items on a Work PC: the user at the screen is an administrator, AutoPlay not off for USB / CD, no lock within 15 min, remote-access programs installed = Warning |
| Windows support and licence | end of security updates for this Windows release (dates with their source in `thresholds.json` → `supportDates`), activation, TPM, Secure Boot, Windows 11 requirements (Windows 10 only), Office release | Windows / Office out of support = Critical, ending within 90 days = Warning; an **Insider / preview build** (enrolled, or newer than every build listed) = Info "support follows the Insider programme"; not activated = Critical, grace period = Warning; no TPM / TPM 1.2 / not ready, Secure Boot off or legacy BIOS = Warning; Windows 10 that misses a Windows 11 requirement = Warning (the CPU is not checked). Windows Server = Info |
| Account and profile | temporary profile (Win32_UserProfile status, `.bak` key in ProfileList, User Profile Service events 1511 / 1515), domain password expiry (days only), user profiles not used for 90 days (number and size) | signed in with a temporary profile = Critical (plain-language steps only, no automatic repair); a `.bak` key or a temporary sign-in of this user in 30 days = Warning, other accounts only = Info. Password (only on a domain member, for a domain account, while a domain controller answers; no card otherwise): expired or ≤ 3 days = Critical, ≤ 14 days = Warning. Old profiles ≥ 20 GB = Warning, less = Info |
| Network and access | proxy (WinHTTP + the user's proxy / setup script, does it answer), mapped network drives (does the file server answer, is the letter taken by a USB stick), network profile Public / Private, hosts file (counts only), DNS servers set by hand (counts only), VPN adapters | a proxy that does not answer = Warning; a proxy that answers = Info on a Work PC, Warning on a Home PC; set by group policy = Info. A mapped drive whose server does not answer, or whose letter is taken = Warning. A Public network = Warning on a Work PC. hosts file moved or with Microsoft / sign-in / security sites = Warning, other entries = Info. DNS set by hand to an unknown public server = Warning; a domain PC with public DNS set by hand = Warning on a Work PC. A VPN connected without an address = Warning |
| Office apps: Outlook and Teams | Microsoft 365 / Office version and update channel (Click-to-Run), Outlook mail profiles (count), OST / PST sizes, add-ins Outlook disabled (`Resiliency\DisabledItems`), Outlook in safe mode, new / classic Teams and its cache size, Office / Microsoft sign-ins in Credential Manager (count). Per-user data of the user at the screen | an OST / PST > 40 GB (Outlook's limit is 50 GB) = Warning; Teams cache > 2 GB = Warning; Work PC on a preview / Beta channel = Warning. An app that is not installed, disabled add-ins, safe mode and the sign-in count = Info. Sizes and counts only: never file names, profile or account names, e-mail addresses or credential values |
| OneDrive and files | OneDrive installed / switched off by policy, accounts signed in (work or school / personal: the kind only), running for the user at the screen, Known Folder Move (Desktop / Documents / Pictures inside a OneDrive folder, `KFMBlockOptIn` policy), **indirect** signs of sync problems: a sync folder that is gone, conflict copies (`<name>-<PC name>.<ext>`), paths of 400+ characters inside a OneDrive folder (walked for at most 5 s, junctions never followed) | signed in but not running = Warning; Work PC with only a personal account = Info; not installed / nobody signed in / off by policy = Info. Desktop or Documents not in OneDrive = Warning on a Work PC (Info on a Home PC, Info when IT blocks it). A sync folder that is gone, a path too long to sync, or 10+ conflict copies = Warning, 1-9 conflict copies = Info. The card says these signs are indirect: OneDrive has no official interface for its sync errors |
| Search and browser | Windows Search service (WSearch) and start type, index being rebuilt (`SetupCompletedSuccessfully`), Search errors in the Application log (7 days), Outlook mail in the index (one yes / no question to the index: "is there at least one e-mail?"), policy `PreventIndexingOutlook`, index size (Administrator rights); default browser, Edge / Chrome cache size (Cache, Code Cache, GPUCache of every profile) | service disabled or stopped = Warning; classic Outlook with a mail profile but no e-mail in the index = Warning ("Outlook search finds nothing"); index > 20 GB = Warning; browser cache > 2 GB = Warning. Index being rebuilt, Search errors, Outlook kept out by policy, default browser = Info |
| System hygiene | automatic services that are stopped (not delayed, trigger-start or self-stopping ones), group policy errors (GroupPolicy 1129 / 1055 / 1058, 7 days), Intune / MDM on Entra PCs (`dsregcmd`), computer certificates that can sign in to a network or VPN | a stopped service = Warning; group policy errors = Info (none on a domain PC = OK, no card otherwise); MDM address set or not = Info (no card without Entra); a certificate that expires within 30 days, or expired in the last 90 days, without a newer one = Warning |

**PC profile.** Choose **Home PC** or **Work PC** in the left panel.
- On a Home PC, encryption and domain / Entra results are Info only, the group-policy tool is hidden, and Office on a preview / Beta update channel is OK.
- On a Home PC the Cyber Essentials-only security cards are Info instead of Warning: administrator for daily work, AutoRun / AutoPlay, lock after inactivity, remote-access programs. Firewall, UAC, SMBv1, Remote Desktop, automatic sign-in and the built-in accounts are judged the same in both profiles.
- Network and access: a proxy that answers is Info on a Work PC (usually the company's) and a Warning on a Home PC (leftover or malware); a Public network is a Warning on a Work PC and Info on a Home PC (right for a café); public DNS set by hand on a domain PC is a Warning on a Work PC only. The domain password expiry is Info on a Home PC.
- OneDrive: Desktop / Documents not in OneDrive (Known Folder Move off) is a Warning on a Work PC and Info on a Home PC; only a personal OneDrive account is Info on a Work PC and OK on a Home PC.
- Everything else works the same in both profiles.

## What it fixes

Fixes are offered on the card they belong to, and always under **Quick tools** in the left panel.

**Fix all safe issues** (button above the results, shown when there is something safe to fix):
- you get one plan with the order, the exact commands and the expected time, and can untick any fix;
- one confirmation runs them all;
- a failed fix is marked *Failed ❌*, and the next one still runs;
- a summary at the end shows *Fixed ✅ / Still a problem ⚠️ / Failed ❌* for each fix.

| Safe (can run in the batch) | Command |
| --- | --- |
| Flush DNS cache | `ipconfig /flushdns` |
| Update Defender signatures | `Update-MpSignature` |
| Run Defender quick scan | `Start-MpScan -ScanType QuickScan` |
| Turn on real-time protection | `Set-MpPreference -DisableRealtimeMonitoring $false` |
| Restart Windows Update service | `Restart-Service wuauserv` (installs nothing) |
| Scan for hardware changes | `pnputil /scan-devices` |
| Sync time now | `Start-Service w32time; w32tm /resync` |
| Restart audio services | `Stop-Service AudioEndpointBuilder -Force`, `Start-Service AudioEndpointBuilder`, `Start-Service Audiosrv` (+ the dependent services that were running) |
| Clear print queue and restart spooler (stuck jobs only) | `Stop-Service Spooler -Force`, delete `*.SPL / *.SHD` in `System32\spool\PRINTERS`, `Start-Service Spooler` |
| Refresh group policy (Work PC in a domain only) | `gpupdate /force` |

| Needs your decision (own button, never in the batch) | Why |
| --- | --- |
| Renew IP address | the connection drops for a few seconds |
| Repair Windows system files: DISM `/RestoreHealth`, then `sfc /scannow` | 20–45 min, needs internet. It starts only with admin rights, internet and ≥ 10 GB free. The result is read from CBS.log, so it works on any Windows language |
| Free up disk space | you tick what to clean: temp files older than 1 day, Recycle Bin (never ticked by default), Delivery Optimization files, DISM `/StartComponentCleanup` (never `/ResetBase`) |
| Clean Windows Update download cache | offered only above 1 GB, and not while Windows waits for a restart or is installing updates. It stops `wuauserv` and `bits`, empties `SoftwareDistribution\Download`, and always starts both again |
| Start the Print Spooler | deletes nothing, but the spooler may have been stopped on purpose |
| Disable startup programs | you tick the programs. They are switched off exactly as Task Manager does it (`StartupApproved`); nothing is deleted. Windows security and driver / system items are never offered, and Store apps neither (Task Manager switches those) |
| Enable startup programs again | lists only what PC Scanner switched off on this PC (`startup-changes.json` next to `Start.bat`, names only) |
| Schedule memory test | opens Windows Memory Diagnostic (`mdsched.exe`), where you choose "Restart now and check" or "next start"; the test runs before Windows starts (15-30 min or more). PC Scanner restarts nothing itself. Offered on every memory card |
| Restart PC | offered for a long uptime only: `shutdown /r /t 60`, with a 60 s countdown whose "Cancel restart" runs `shutdown /a` |
| Turn on Windows Firewall | can block Remote Desktop to this PC, file sharing, network printers / scanners and business apps that wait for incoming connections. Not offered when another firewall is active or a group policy switches it off |
| Turn on UAC / Ask administrators again (UAC) | old programs that expect admin rights without asking may prompt or fail; turning UAC on needs a restart |
| Turn off SMBv1 | very old NAS boxes, scan-to-folder printers and Windows XP / 2003 shares stop working; needs a restart |
| Require NLA for Remote Desktop | very old RDP clients cannot connect, and an expired password cannot be changed over RDP. Not offered when a group policy sets it. PC Scanner never switches Remote Desktop itself off |
| Turn off automatic sign-in | kiosk / meeting-room PCs wait at the sign-in screen. The stored password is deleted **without being read** |
| Disable the built-in Administrator / Disable the Guest account | offered only when **another enabled administrator** exists (or domain / Entra administrators are in the Administrators group) and you are not signed in with that account. Otherwise the card explains why (lockout risk). The same check runs again right before the change |
| Turn off AutoRun / AutoPlay | USB sticks and CDs no longer open anything by themselves (policy for all users) |
| Reset the WinHTTP proxy | `netsh winhttp show proxy` (the old value goes into the fix output), then `netsh winhttp reset proxy`. On a company network that only lets traffic out through that proxy, Windows Update and other services lose the internet |
| Switch off the user's proxy | for the user signed in at the screen: proxy and setup script (PAC) off, "Automatically detect settings" kept; the old values go into the fix output without passwords. Not offered when a group policy sets the proxy. Websites, Outlook and Teams can stop connecting on a company network that needs it |
| Reconnect mapped drives | opens each mapped drive whose server answers in File Explorer as the signed-in user (without Administrator rights): Windows reconnects it and may ask for the password. Nothing is deleted or mapped anew; drives whose server does not answer are skipped |
| Set network to Private | you tick the Public networks (nothing is ticked first); `Set-NetConnectionProfile -NetworkCategory Private`. Only for a network you trust: on a Private network other devices see this PC and its shared folders. Domain networks are never changed |
| Reset Winsock and TCP/IP | `netsh winsock reset`, `netsh int ip reset`. The network drops at once and a restart is needed; a static IP / DNS set by hand is removed, VPN clients and antivirus web filters may need a repair |
| Clear Teams cache | you tick the new / classic Teams cache (with its size). If Teams is running you are asked first, then it is closed (this Windows session only). Only Microsoft's Teams cache folders of the user at the screen are emptied (`%LOCALAPPDATA%\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams`; the cache folders in `%APPDATA%\Microsoft\Teams`); nothing is deleted when Teams could not be closed. The size freed is logged. You may need to sign in to Teams again |
| Restart OneDrive | `OneDrive.exe /shutdown`, waits until it closed, then `OneDrive.exe /background`, both **as the user at the screen** (through Explorer when PC Scanner is elevated); just starts it when it was not running. Syncing pauses for a moment; nothing is deleted |
| Reset OneDrive | `OneDrive.exe /reset` as the user at the screen; started again when it does not start by itself. The bigger step: a full re-sync (hours with many files), synced SharePoint libraries may need to be added again, "choose folders" choices can be lost, it may ask to sign in. No file is deleted. Offered on problem cards only |
| Rebuild Windows Search index | `Stop-Service WSearch -Force`, `SetupCompletedSuccessfully = 0` (only when the service really stopped), `Start-Service WSearch` (always). Windows deletes the index and builds it again: search in Outlook / File Explorer / Start is incomplete for hours. Not offered while the service is disabled |
| Clear browser cache | you tick Edge / Chrome (with the cache size; a running browser is not ticked). Only `Cache`, `Code Cache` and `GPUCache` of each profile of the user at the screen are emptied, **only while that browser is closed**: PC Scanner never closes a browser (tabs and forms would be lost), a running one is skipped with a message. Cookies, passwords, history, bookmarks and extensions are never touched |
| Turn off Fast Startup | `HiberbootEnabled = 0`; hibernation itself is not changed. Starting from a shut down takes a little longer. Works from the next shut down, no restart needed. Offered on the Info card; not offered when a group policy sets it |
| Start a stopped automatic service | you tick the services (nothing is ticked first). Right before the start PC Scanner checks that the service is still automatic, and afterwards that it really runs. A service may have been stopped on purpose |

**What's using space** (button on the free-space card of a data drive): the 10 biggest folders of the drive, biggest first; click one to see the folders inside it, one level at a time, or open it in File Explorer. It reads in the background (the window stays usable, and it can be stopped), skips what it has no access to and says how many. It only shows and opens folders: there is no delete.

**Show details** (buttons on three cards, read in the background, names and numbers only; the fixes stay on the cards):
- **Show startup items:** every startup entry (Run keys, Startup folders, Store apps, Task Manager's on / off state) with its source and publisher, marked "System" for Windows, Microsoft and driver programs, and a button to open Task Manager's startup page.
- **Show what's using memory:** the top 15 programs by memory and the top 10 by processor; a program's processes are added together.
- **Show stopped services:** every stopped automatic service with its display name, service name and start type, including the ones that are normally stopped.

Tools that change nothing: Open Device Manager, Open Reliability Monitor, Generate battery report (saved to `reports\`), Open sound settings, Open camera / microphone privacy settings, Open lock screen settings (`ms-settings:sound`, `privacy-webcam`, `privacy-microphone`, `lockscreen`), Start Outlook in safe mode (`outlook.exe /safe`, refused while Outlook runs, started **without** Administrator rights through Explorer), Open Mail profiles (`control mlcfg32.cpl`). PC Scanner never changes privacy settings itself.

## Safety rules

Every fix goes through the same steps (`src/fixes/Fixes.ps1`):

1. **Allowlist.** Only fixes defined in `src/fixes/*.Fixes.ps1` exist. The background runner starts only listed System32 programs, listed cmdlets and its own listed functions. Nothing is ever run from a text string.
2. **Administrator** rights, plus a fix's own pre-checks (internet, free space, no pending restart). If something is missing, the tool explains it and does not start.
3. **Confirmation.** What happens, in plain words, the risk, and the exact command.
4. **Restore point** before the first fix of the session.
   - If System Protection is off, the tool asks before turning it on.
   - Windows allows one restore point per 24 h; the tool says so and continues.
   - On any other error it asks whether to continue without one.
5. **Background run** with a progress bar (live % for DISM and SFC); the window stays usable.
   - Every step has a timeout, and a step that times out is stopped together with the programs it started.
   - A service that was stopped is always started again, with its own 60 s, together with the dependent services that were running.
   - If you close PC Scanner during a fix, stopped services are started again right away.
6. **Re-check** of the affected check; the card shows the result.
7. **Log.** One line per action in `logs\actions-*.log`, the full output in `logs\output\`, and the fixes in "Copy for ticket" and the HTML report.

Security settings, encryption, network access (proxy, mapped drives, network profile), hardware health, OneDrive, Search / browser and System hygiene fixes are never in "Fix all safe issues": their categories are on the batch never-list, and so are the Winsock / TCP-IP reset, the memory test and turning off Fast Startup. Each one warns what could stop working, and Quick tools show them only when a card of the last scan offers them (the Winsock / TCP-IP reset is always there).

Deleting files is limited to fixed folders: the user's and Windows' Temp folders, `spool\PRINTERS`, `SoftwareDistribution\Download`, the Teams and browser cache folders above.
- Personal folders (Desktop, Documents, Downloads, OneDrive, …) are always refused, those of the account PC Scanner runs as and those of the user at the screen.
- Links are never followed, and this is checked again right before each delete.
- PowerShell modules are loaded only from Windows' own folders.

## Privacy

- **Never read:** passwords, BitLocker keys or key protectors, device / tenant IDs, e-mail addresses, print-job document names, Windows product keys.
- **The user at the screen:** per-user settings (proxy, mapped drives, temporary profile, AutoPlay, screen saver, OneDrive, Office / Teams, default browser and browser cache) are read for the person signed in at the screen (owner of `explorer.exe` → their SID → `HKU\<SID>`), not for the administrator PC Scanner may be elevated as. The SID stays in the background worker and the user name is never read; any SID in a message is replaced by `<user>` before it reaches a card, a log, the report or "Copy for ticket".
- **Network and access / account:** the hosts file and DNS servers are shown as counts and flags only, never their entries or addresses; mapped drives by letter only (never the share path, which often contains the user name, or the account they were mapped with); proxy addresses without credentials; the domain password expiry as days only (never the date or account name); old profiles as number and size only.
- **Security settings:** accounts are counted and flagged by their number (500 = built-in Administrator, 501 = Guest), never by name; their SIDs stay in the background worker. For the auto sign-in password only the registry value *names* are listed. Windows activation is read as a status number and the licence channel (Retail / OEM / Volume).
- **Hardware health:** device names, counts, disk numbers ("disk 1") and drive letters only. Serial numbers (BIOS, monitors) and device IDs are never read; volume GUIDs in disk events are dropped in the background worker.
- **OneDrive, Search and browser:** the account kind (work or school / personal), yes / no flags, counts and sizes only. Sync folder paths, file and folder names, e-mail addresses (`UserEmail`), organisation names and the `KFMSilentOptIn` tenant ID are never read out of the background worker; the OneDrive folders are walked for counts only. The search index is asked one yes / no question; no search result, URL or browsing data is read. Error messages lose every path and SID (`Hide-UserText`) before they reach a card or a log.
- **System hygiene:** service names and exit codes, counts, event IDs and days only. The account a service runs as and its path, event messages, certificate subjects, issuers, thumbprints and private keys never leave the background worker (subjects are compared in memory to see whether a certificate was renewed). The MDM address is reduced to yes / no. Program crashes and failed updates: file names, KB numbers and error codes only, and the region and keyboard layout as codes.
- **Office:** Outlook profiles are counted and OST / PST files are listed by type and size only. Saved sign-ins are counted from `cmdkey /list` (which never shows passwords): its target / user lines are compared in memory and dropped right away, never stored, logged or shown. Disabled add-ins are shown by name only, never by path.
- **What's using space:** real folder names and paths appear only in its own window. "Copy for ticket" and the HTML report get generic names ("Games folder: 64 GB"), unknown folders are "Other folders", and the log gets counts only.
- **Show details lists:** names and numbers only, in their own window. No command lines, no file paths, no service accounts; the user name is replaced in a name that holds it. Nothing goes to "Copy for ticket" or the HTML report, and the log gets counts only.
- **"Copy for ticket" and the HTML report** filter e-mail addresses, GUIDs, device IDs, MAC and IPv6 addresses and account SIDs.
- **"Hide names"** in the report dialog replaces the PC name, user name, Wi-Fi name, organisation and domain with `PC-1`, `User`, `WiFi-1`, `Org-1` and `domain-1`.
- **The battery health check** needs a temporary XML file from `powercfg`, and deletes it at once.
- **Dates** are always written as `yyyy-MM-dd HH:mm` (Gregorian calendar), whatever the Windows language.

## Tests

Double-click **`RunTests.bat`**. Use `RunTests.bat /nopause` for scripts; the exit code is the number of failed tests.

- About 1,900 Pester tests (about 1,400 in the public edition) (Pester 3.4, part of Windows PowerShell 5.1) check every limit, every fix's decisions, the safety and privacy rules, and that every text exists in both languages.
- They use fake data and change nothing on the PC, and no Administrator rights are needed. One exception reads this PC: `RoundTrip.Tests.ps1` runs every real collector once, read-only, to check that its facts survive the serializer PowerShell Remoting uses.

## Code layout

```
Start.bat                     launcher (UAC, hidden console)
Запустити PC Scanner.bat      USB launcher: like Start.bat, but UAC declined = view-only mode
README-USB.txt                USB steps for the person at the PC (uk + en)
RunTests.bat                  runs tests\*.Tests.ps1 (and the tests in its subfolders)
src/PCScanner.ps1             main script: settings, texts, check registry, UI, ticket
src/checks/<Name>.Collect.ps1 reads the PC (background runspace)
src/checks/<Name>.ps1         decides OK / Warning / Critical from those facts (never reads the PC itself)
src/fixes/*.Fixes.ps1         fix definitions (the allowlist)
src/fixes/Fixes.ps1           the safety framework; Batch.ps1 = "Fix all safe issues"
src/engine/                   loaded before every background job: Facts.ps1 (Get-ValueOrNull), SignedInUser.ps1 (the user
                              at the screen, their HKU\<SID> hive and folders), Reads.ps1 (read-only helpers of checks and fixes)
src/transport/                how a scan reaches a PC: Transport.ps1 (the contract), Transport.Local.ps1, ScanContext.ps1
                              (where the results come from), RemoteHooks.ps1 (stand-ins that refuse, for a module this edition does not have)
src/fixes/Fix.Run.ps1         background runner: allowlists, steps, cleanup and restore point functions, Start-AsSignedInUser
src/report/Report.ps1         HTML report
src/details/                  "Show details" on the startup, memory and services cards: CardDetails.Collect.ps1 reads (background), CardDetails.ps1 the lists and their window
src/space/                    "What's using space": SpaceUsage.Collect.ps1 reads the folder sizes (background), SpaceUsage.ps1 the list and its window
src/config/thresholds.json    all limits, and the Windows / Office support dates (supportDates); src/lang/*.json all texts and the glossary
```

- **Per-user settings:** read them with `Get-SignedInUser` / `Get-UserRegValue` (`src/engine`, always loaded), never from `HKCU:` directly, and return only `Source` / `OtherUser` from the collector, never the SID. Per-user **files** come from `Get-UserShellFolder` (their `User Shell Folders`, `%USERPROFILE%` = their profile), never from `$env:LOCALAPPDATA` / `[Environment]::GetFolderPath`. Pass error messages through `Hide-UserText`.
- **To add a check:**
  - write `<Name>.Collect.ps1` (returns facts) and `<Name>.ps1` (`ConvertTo-<Name>Results`);
  - register it with `New-CheckDefinition` in `PCScanner.ps1`;
  - add `checks.<id>`, `category.<id>` and `result.<key>.*` texts in both languages, with `whyLine` and `next` (one line each) on every result;
  - new technical term: add it to `glossary` in both languages (`terms`: the forms to mark, `tip`: one plain line).
- **To add a fix:**
  - call `New-FixDefinition` in a `*.Fixes.ps1` file (`-Ask` adds a yes / no question after the confirmation, e.g. "Close Teams now?");
  - add any new program or cmdlet to the allowlist in `Fix.Run.ps1`;
  - add `fixes.<id>.title/short/what` in both languages.
- **To add a transport:** implement the members listed in `src/transport/Transport.ps1`. Start-Scan and Step-Scan need nothing else. Fixes are allowed only when the scan's `Source` is `Local` (`Test-FixesAllowed`).
- **Afterwards, run the tests.** `Structure.Tests.ps1` and `Texts.Tests.ps1` catch a decision file that reads the PC and a missing text.

## Known limitations

- **Laptops with two batteries:** health is taken from the first battery Windows lists. The two capacity lists are not guaranteed to be in the same order, so it may mix them.
- **IPv6-only networks** show "no IPv4 address". Such networks are still rare for home and office PCs, so there is no separate IPv6 test yet.
- **DNS** is tested with a 4 s limit. On a very slow PC the first lookup loads a Windows module and can come close to that limit.
- **Encryption without Administrator rights** may show as "unknown". Explorer's protection value 5 is documented both as "on" and "suspended", so it is not guessed.
- **When the window's own time limit for a fix runs out,** the background step is not interrupted. Windows commands cannot be stopped safely halfway, so it finishes on its own.
- **`DisableResetbase` is not checked.** Whether this registry value changes what `/StartComponentCleanup` removes could not be confirmed.
- **Six small parts of the tool are compiled by Windows into `%TEMP%`** (dark title bar, hidden console, the read-only Core Audio reader for the default speaker, volume and mute, the Explorer launcher that starts Outlook in safe mode without Administrator rights, the fast folder size reader for "What's using space", and the lookup of a Store app's name in its language). PowerShell 5.1 has no way to call these Windows functions without compiling, and walking a whole drive in PowerShell itself would take many times longer.
- **Outlook data files** are looked for in Outlook's default folders only (`AppData\Local\Microsoft\Outlook`, `Documents\Outlook Files`). A PST stored elsewhere is not measured.
- **Office / Teams when PC Scanner is elevated with another account:** Outlook and Teams are read for the user at the screen, but the saved Office sign-ins are not counted (`cmdkey` lists only its own account's vault; the card says so), and the new Teams / new Outlook app packages of another account can only be listed with Administrator rights (otherwise the Teams package folder decides).
- **OneDrive sync errors** have no official interface: the card shows indirect signs only (OneDrive running, a sync folder that is gone, conflict copies, paths of 400+ characters) and says so. A file OneDrive refused for another reason (a blocked file type, a file locked by another program, the storage being full) is not seen; the OneDrive icon next to the clock is the final word. Folders whose own path is longer than Windows' 260-character limit may not be listed by Windows PowerShell 5.1, so their files are not counted. Conflict copies are recognised by this PC's name only.
- **Outlook mail in the search index** can only be checked when PC Scanner runs as the user at the screen (Windows Search answers per account); otherwise the card says "not checked". An Outlook profile set up in the last hours shows "no mail in the index" until Windows has indexed it (the card says so). The **index size** needs Administrator rights.
- **Clear browser cache** never closes a browser. Edge often keeps running in the background (startup boost), so it may have to be closed from its icon next to the clock first. Firefox and other browsers are named as the default browser, but their cache is not measured or cleared.
- **From a mapped network drive** the elevated window may not see the drive letter (Windows UAC behaviour), so run it from a local or USB drive.
- **Windows support dates** are a list in `thresholds.json` (`supportDates`). A new Windows release needs a new build entry there; until then a build newer than every listed one is shown as an Insider / preview build. Extended Security Updates (ESU) enrolment is not detected, so a Windows 10 PC with ESU still shows "out of support" (the card says so).
- **The Windows 11 check does not check the processor** (Microsoft's CPU list); the card points to PC Health Check.
- **The lockout check for the built-in accounts** sees direct members of the Administrators group plus domain / Entra entries; nested domain groups are not expanded. Without Administrator rights the TPM is read with `tpmtool`.
- **Mapped drives:** an elevated window cannot see the drive state of the user's own session (Windows UAC keeps them apart), so the card tests whether each file server answers (TCP 445, or 443 for WebDAV) and whether the letter is taken. A drive that shows a red cross although its server answers is not detected; "Reconnect mapped drives" is offered on the OK card for that case. Drives that a sign-in script maps without saving them are not listed.
- **The domain password expiry** is read from the domain with the account PC Scanner runs as. When the PC is elevated with a local administrator account, the domain does not answer that account and the card shows "could not check".
- **DNS servers** are classified for IPv4 only. **VPN** clients are recognised from a list of products in `Access.Collect.ps1` (adapter descriptions) plus Windows' own VPN connections; an unknown product is not shown.
- **"Turn off SMBv1" takes effect after a restart;** until then the re-check can still show it as on (the result explains this).
- **CPU throttling** is read from Kernel-Processor-Power 37, whose time is counted since Windows' previous report (it can include sleep), so the hours are a signal, not a measurement. Some laptops report a firmware limit all the time because of a BIOS power limit; the card names that as a possible cause. The clock measured now is only judged under load. Temperatures are not read at all.
- **What's using space** shows approximate sizes. It adds up the sizes of the files, so Windows system files that share their data (hard links, mostly `WinSxS`) can count more than once and the total can be above the used space; compressed files count at full size. Without Administrator rights some folders are skipped, so their real size is missing (the window says how many).
- **Startup list and Task Manager:** Store apps are read from their manifests and the state Windows keeps per task, so the list comes close to Task Manager's but can differ: Task Manager names some programs by their file, and a Store app that was uninstalled can leave an old entry for a moment.
- **Free up disk space** empties the temp folder of the account PC Scanner runs as. The Performance card measures the temp folder of the user at the screen, so the two differ when PC Scanner is elevated with another administrator account.
- **USB power surges and selective suspend** are not checked (only devices with a Device Manager error code are): Windows shows the surge as a passing notification and keeps no dependable record of it, and the selective suspend setting alone does not show that it causes a problem.
- **The memory test result** is the newest MemoryDiagnostics-Results event; if the System log was cleared, the card shows "no result".
- **MDM last sync** is not shown, and neither is whether enrolment succeeded: `dsregcmd` only shows that an MDM address is set, and Windows has no documented read-only place for the rest, so the card points to Settings > Accounts > Access work or school.
- **Accounts without a password** are not detected: Windows' "password required" flag does not prove a password is blank, and the only real test is trying to sign in, which a read-only tool must not do.
- **Windows Hello / PIN problems** are not detected: the PIN folder can be read by the SYSTEM account only and the Hello events are not specific, so a read-only check would be a guess.
- **Stopped services:** services that finish their work and stop by themselves with no error are recognised from a short list in `Hygiene.Collect.ps1` (Google updater, Intel TPM provisioning). Another such program shows as a stopped service until it is added there.
- **Failed updates** are matched with later installs by their exact title, so an update replaced by a newer one stays "not installed" until it is older than 30 days.
- **The Work PC update limit** counts any Windows update installed after the monthly release, not that release specifically: a preview or .NET update also resets it.
- **Time zone** is judged only for regions with one zone (UK, Ireland, Ukraine). **Keyboard:** the layouts in `Preload` are the ones the user can switch to; the physical keyboard cannot be detected, so a real US keyboard on a UK PC also shows the Info card.
- **If PC Scanner is closed during a fix,** the stopped service is started again, but its dependent services are not. Only the normal end of a fix knows which of them were running.
