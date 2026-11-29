# nclean

See what temp files, caches and recycle bins take up on a Windows machine, and purge what you select. One PowerShell 7 script, no modules, for any Windows machine: a desktop, an RDP server, a mail server.

## Install

```
git clone https://github.com/wjk22/neo-windows-cleaner
cd neo-windows-cleaner
powershell -ExecutionPolicy Bypass -File install.ps1
```

`install.ps1` runs under Windows PowerShell 5.1. It shows what it will do, asks once, and asks for administrator rights once. Then it installs PowerShell 7 if it is missing, copies nclean to `C:\Program Files\nclean` and puts the `nclean` command on the PATH of the computer. After that, open a new console and type `nclean`.

PowerShell 7 comes from winget where winget is there. Otherwise, as on Windows Server 2019 and 2022, `install.ps1` downloads the MSI of Microsoft's current long-term release from github.com/PowerShell into an administrator-only folder under Program Files. It verifies Microsoft's signature and installs the MSI from that folder.

`install.ps1 -Uninstall` removes nclean and its PATH entry again.

You can also run the script without installing it: `pwsh -File nclean.ps1` from a local folder. From a mapped network drive that doesn't work, because the elevated console does not see the drive; install it instead.

- **PowerShell 7** is required.
- **Administrator rights** are required. Started without them, nclean asks for elevation once.
- `nclean -Log` (or `-l`) creates a new `nclean-YYYY-MM-DD-HHMM-log.md` in the folder nclean was started from and keeps it open. It writes the confirmed plan, including the selected lines and paths and their age rules, before starting each purge. If writing the plan fails, the purge never starts. After the purge it records each line's totals, the skipped files and their reasons, and the purged files.
- `nclean -List` (or `-li`) prints the overview as plain text and purges nothing. The same happens when the output is redirected or the console cannot do full screen.

## The screen

The system lines come first: `C:\Temp`, `C:\Windows\Temp`, the Windows Update downloads and the like. Then comes one line per user, which sums up that user's temp folder, caches and recycle bin. Users who are logged on are marked. Sizes fill in while they are counted, so you can start right away.

Open a line to see what is in it: a user's line opens their folders, a folder opens its contents. The bar at the top always shows how much is selected and the age filter in force.

## Keys

| Key | What it does |
| --- | --- |
| `↑` `↓` | move (also `k` `j`, PgUp, PgDn, Home, End) |
| `→` or Enter | open the line |
| `←` | back one level |
| Space | select or deselect the line under the cursor |
| `v` | list every file of the line that a purge would take |
| `a` | age filter: every file, older than a week, older than a month |
| `p` | purge what is selected, after one confirmation with the total |
| `r` | count again |
| Esc | back one level; at the top, quit |
| `q` | quit |

Selecting a line selects everything in it. Open it and press Space on one of its lines to take just that one out again.

`p` first shows what will go and how much, then asks once: `Purge 4.2 GB in 18,311 files?` Only `y` purges. A purge is permanent; nothing goes to the recycle bin. Afterwards nclean lists the files it skipped.

## What it looks at

**System:** `C:\Temp`, `C:\Windows\Temp`, `C:\Windows\SystemTemp`, the Windows Update download cache, Windows error reports, crash dumps (minidumps, `MEMORY.DMP`, live kernel reports), the service accounts' temp folders, and stray `.tmp` files found by searching `C:\` (top level only), `C:\Windows` and `C:\ProgramData`.

**Per user:** `AppData\Local\Temp`, the Internet cache (`INetCache\IE` and `Low`), the cache folders of Edge, Chrome and Firefox, the Teams cache (classic and new), error reports, crash dumps, and the recycle bin (`$Recycle.Bin\<SID>` on every fixed drive, shown by user name).

**On a server with Exchange:** one more line, *Exchange logs*. See below.

## What it never does

- **It never touches user data.** Documents, Desktop, Downloads, Pictures, Music, Videos, Favorites and OneDrive folders are never entered. Of a browser profile, only the cache folders are looked at: no bookmarks, passwords, history or settings. Outlook's and Office's folders inside `INetCache` are left alone, because people work on attachments and drafts there.
- **It never forces anything.** A file that is in use is skipped and counted, and listed after the purge. The only thing nclean changes on a file is a read-only attribute.
- **It never purges through links.** Junctions, symbolic links and cloud placeholders are skipped. If the line's anchor or any parent of the anchor is a link, the whole line is skipped and nclean names the link.
- **It never trusts a path twice.** A user owns their own Temp and could swap a folder for a link while nclean is at work. So for every file and folder it purges, nclean opens that object itself, asks Windows through the open handle where it really is, and removes that same object only if it is exactly where its path says. A link it meets is named in the list of skipped files as "not where its path says".
- **A file written to since it was counted stays.** The purge reads the file's times through the same handle and keeps it if it was written to after the line was counted, or is younger than the age rule. An open writer makes the file count as in use. In a recycle bin, the age still counts from when a file was thrown away.
- **Younger than a day stays** where someone may be working right now, whatever the age filter says: for users who are logged on (or whose profile is in use), `C:\Windows\Temp`, `C:\Windows\SystemTemp`, the Windows Update downloads, the service accounts' temp folders, the `.tmp` search and the Exchange logs. These lines show `>1d`. Who is logged on is checked again right before a purge. In a recycle bin, age counts from when a file was thrown away.
- **It never removes a folder that still holds anything.** Folders a purge leaves empty are removed in temp folders, unless they were created or written to within the age rule; in cache folders they stay.

## Exchange

On a server with Exchange installed, the line *Exchange logs* covers:

- the **IIS logs**: each site's `logFile.directory` from IIS's configuration, with `C:\inetpub\logs\LogFiles` as the fallback (`*.log` only);
- Exchange's own **diagnostic logs**: the `Logging` folder under the install path from the registry (`HKLM\SOFTWARE\Microsoft\ExchangeServer\v15\Setup`, `MsiInstallPath`), `*.log`, `*.blg` and `*.etl` only. Every subfolder is a line of its own.

"Older than a month" is the usual age filter on a mail server.

**nclean never touches the database transaction logs.** Those are the `*.log` files of the mailbox databases. Removing them by hand can make a database unrecoverable. nclean requires a full transaction-log folder path for every database in Active Directory. If any log path is missing, it leaves out the whole Exchange line and says so. It also excludes the database and system folders when available, and compares resolved paths for folders it can open. As a second guard, any folder that holds database files (`*.edb`, `*.chk`, `*.jrs`) is skipped whole.

## Colours

nclean uses the wjk-classic palette in truecolour, falls back to plain ANSI colours where truecolour isn't available, and uses no colour at all when `NO_COLOR` is set.

## The rules

All paths, patterns, exclusions and age rules are in one block near the top of `nclean.ps1` ("Part 2: the rules").

## Version

`MAJOR.MINOR.n`: `MAJOR.MINOR` is in the file `VERSION`, and `n` counts the commits since `VERSION` last changed. nclean shows it in the top left corner.

## License

MIT, see [LICENSE](LICENSE).
