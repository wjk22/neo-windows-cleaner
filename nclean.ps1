<#
.SYNOPSIS
  nclean: see what temp files, caches and recycle bins take up on a Windows
  machine, and purge what you select.

.DESCRIPTION
  Full screen, keyboard only. System folders first, then one line per user.
  Arrows move and open, Space selects, v lists the files, a changes the age
  filter, p purges the selection after one confirmation, Esc goes back.

  Needs PowerShell 7, and administrator rights, which it asks for once.
  User data (Documents, Desktop, Downloads, browser profiles) is never touched.

.PARAMETER Log
  Alias -l. Write nclean-YYYY-MM-DD-HHMM-log.md into the folder nclean was
  started from: every purge, every purged file and every skipped one.

.PARAMETER List
  Print the overview as plain text and exit (-li for short). Nothing is purged.

.EXAMPLE
  .\nclean.ps1
#>
#Requires -Version 7.0
[CmdletBinding()]
param(
    [Alias('l')][switch]$Log,
    [switch]$List,
    [switch]$Elevated,      # set by nclean itself when it restarts as administrator
    [string]$StartDir       # likewise: the folder it was started from, where the log goes
)

# MAJOR.MINOR is in the file VERSION; the last number counts the commits since VERSION last changed.
$NcVersion = '0.1.3'

# ============================================================================
# Part 1: start. PowerShell 7 is required; administrator rights are asked for
# once.
# ============================================================================

if (-not $IsWindows) {
    Write-Host 'nclean is for Windows.'
    exit 1
}

function Get-NcHere {
    # the folder nclean was started from
    return (Get-Location -PSProvider FileSystem).ProviderPath
}

function Get-NcUncPath([string]$Path) {
    # A mapped network drive is not there in the elevated console; its \\server\share is.
    $root = [System.IO.Path]::GetPathRoot($Path)
    if ($root -notmatch '^[A-Za-z]:\\$') { return $Path }
    if ([System.IO.DriveInfo]::new($root).DriveType -ne [System.IO.DriveType]::Network) { return $Path }
    $remote = [string](Get-PSDrive -Name $root.Substring(0, 1) -ErrorAction SilentlyContinue).DisplayRoot
    if (-not $remote.StartsWith('\\')) {
        $remote = [string](Get-ItemProperty -LiteralPath ('HKCU:\Network\' + $root.Substring(0, 1)) -ErrorAction SilentlyContinue).RemotePath
    }
    if (-not $remote.StartsWith('\\')) { return $Path }
    return ($remote.TrimEnd('\') + '\' + $Path.Substring(3)).TrimEnd('\')
}

function Format-NcArg([string]$Text) {
    # one quoted argument; a backslash before the closing quote would escape it
    if ($Text.EndsWith('\')) { $Text += '\' }
    return '"' + $Text + '"'
}

# Full screen needs a real console that understands VT; otherwise the overview is printed.
$NcPlain = $List -or [Console]::IsOutputRedirected -or [Console]::IsInputRedirected -or -not $Host.UI.SupportsVirtualTerminal

$NcIsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $NcIsAdmin) {
    if ($Elevated -or $NcPlain) {
        Write-Host 'nclean needs administrator rights. Start it from an elevated console.'
        exit 1
    }
    $drive = [System.IO.Path]::GetPathRoot($PSCommandPath)
    if ($drive -notlike '\\*' -and [System.IO.DriveInfo]::new($drive).DriveType -eq [System.IO.DriveType]::Network) {
        Write-Host 'nclean is on a mapped network drive, and an elevated console does not see that drive.'
        Write-Host 'Run install.ps1 once (it puts nclean on this computer), or copy nclean.ps1 to a local folder.'
        exit 1
    }
    try {
        $line = '-NoLogo -NoProfile -ExecutionPolicy {0} -File "{1}" -Elevated' -f (Get-ExecutionPolicy), $PSCommandPath
        # The elevated console starts in System32: the start folder goes along, fixed now.
        if ($Log) { $line += ' -Log -StartDir ' + (Format-NcArg (Get-NcUncPath (Get-NcHere))) }
        Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -ArgumentList $line
        exit 0
    } catch {
        Write-Host 'nclean needs administrator rights, and the elevation was not granted.'
        exit 1
    }
}

# where the log goes, if one is asked for
$NcLogDir = $null
if ($Log -and -not $NcPlain) {
    if ($StartDir) { $NcLogDir = $StartDir } else { $NcLogDir = Get-NcHere }
}

# ============================================================================
# Part 2: the rules. Every path, pattern, exclusion and age rule is here, so
# this part can be carried over as it is (to the Go port, for one).
#
#   Kinds     how a place is walked
#   System    the system lines, in screen order
#   User      the folders summed up in a user's line, relative to the profile
#   Protected where nclean never goes, whatever a line says
#   Exchange  the extra line on a server with Exchange
#
# In a path, %NAME% is an environment variable and * stands for one folder
# name. Links (junctions, symbolic links, cloud placeholders) are never
# followed and never purged.
# ============================================================================

$NcRules = @{
    # The a key: every file, older than a week, older than a month.
    AgeFilters = @(0, 7, 30)

    # Where someone may be working right now (logged-on users, the service
    # accounts, Windows Update, the .tmp search, Exchange), files younger than
    # this many days stay, whatever the age filter says.
    FloorDays = 1

    Kinds = @{
        # everything below the folder; folders left empty are removed
        All     = @{ Recurse = $true; Ext = $null; RemoveDirs = $true }
        # the same, but the folders stay: a running program expects them
        Cache   = @{ Recurse = $true; Ext = $null; RemoveDirs = $false }
        # a user's recycle bin: age counts from when a file was thrown away
        Recycle = @{ Recurse = $true; Ext = $null; RemoveDirs = $true; Recycle = $true; Keep = @('desktop.ini') }
        Dumps   = @{ Recurse = $true; Ext = @('.dmp'); RemoveDirs = $false }
        Tmp     = @{ Recurse = $true; Ext = @('.tmp'); RemoveDirs = $false }
        TmpTop  = @{ Recurse = $false; Ext = @('.tmp'); RemoveDirs = $false }
        # A folder that holds database files (Ese) is skipped whole.
        ExLog   = @{ Recurse = $true; Ext = @('.log', '.blg', '.etl'); RemoveDirs = $false; Ese = @('.edb', '.chk', '.jrs') }
        IisLog  = @{ Recurse = $true; Ext = @('.log'); RemoveDirs = $false; Ese = @('.edb', '.chk', '.jrs') }
    }

    System = @(
        @{ Label = '%SystemDrive%\Temp'; Kind = 'All'; Paths = @('%SystemDrive%\Temp') }
        @{ Label = '%SystemRoot%\Temp'; Kind = 'All'; Floor = $true; Paths = @('%SystemRoot%\Temp') }
        @{ Label = '%SystemRoot%\SystemTemp'; Kind = 'All'; Floor = $true; Paths = @('%SystemRoot%\SystemTemp') }
        @{ Label = 'Windows Update downloads'; Kind = 'All'; Floor = $true; Paths = @('%SystemRoot%\SoftwareDistribution\Download') }
        @{ Label = 'Windows error reports'; Kind = 'All'; Paths = @(
                '%ProgramData%\Microsoft\Windows\WER\ReportArchive'
                '%ProgramData%\Microsoft\Windows\WER\ReportQueue'
                '%ProgramData%\Microsoft\Windows\WER\Temp') }
        @{ Label = 'Crash dumps'; Parts = @(
                @{ Kind = 'Dumps'; Paths = @('%SystemRoot%\Minidump', '%SystemRoot%\LiveKernelReports'); Files = @('%SystemRoot%\MEMORY.DMP') }
                @{ Kind = 'All'; Paths = @(
                        '%SystemRoot%\System32\config\systemprofile\AppData\Local\CrashDumps'
                        '%SystemRoot%\ServiceProfiles\LocalService\AppData\Local\CrashDumps'
                        '%SystemRoot%\ServiceProfiles\NetworkService\AppData\Local\CrashDumps') }) }
        @{ Label = 'Service accounts'' temp'; Kind = 'All'; Floor = $true; Paths = @(
                '%SystemRoot%\System32\config\systemprofile\AppData\Local\Temp'
                '%SystemRoot%\ServiceProfiles\LocalService\AppData\Local\Temp'
                '%SystemRoot%\ServiceProfiles\NetworkService\AppData\Local\Temp') }
        # Found by searching. Never inside a user profile.
        @{ Label = 'Stray .tmp files'; Floor = $true; Browse = $false; Parts = @(
                @{ Kind = 'TmpTop'; Label = '%SystemDrive%\ (top level only)'; Paths = @('%SystemDrive%\') }
                @{ Kind = 'Tmp'; Paths = @('%SystemRoot%'); Prune = @(
                        '%SystemRoot%\WinSxS', '%SystemRoot%\Installer', '%SystemRoot%\servicing', '%SystemRoot%\assembly'
                        '%SystemRoot%\SoftwareDistribution', '%SystemRoot%\Temp', '%SystemRoot%\SystemTemp', '%SystemRoot%\CSC'
                        '%SystemRoot%\ServiceProfiles'
                        '%SystemRoot%\System32\config', '%SystemRoot%\System32\DriverStore') }
                @{ Kind = 'Tmp'; Paths = @('%ProgramData%'); Prune = @('%ProgramData%\Microsoft\Windows\WER') }) }
    )

    User = @(
        @{ Label = 'Temp'; Kind = 'All'; Paths = @('AppData\Local\Temp') }
        # Only IE and Low: Content.Outlook, Content.Word and Content.MSO hold
        # attachments and drafts people are still working on.
        @{ Label = 'Internet cache'; Kind = 'Cache'; Paths = @(
                'AppData\Local\Microsoft\Windows\INetCache\IE'
                'AppData\Local\Microsoft\Windows\INetCache\Low') }
        # Of a browser profile, the cache folders and nothing else.
        @{ Label = 'Edge cache'; Kind = 'Cache'; Paths = @(
                'AppData\Local\Microsoft\Edge\User Data\*\Cache'
                'AppData\Local\Microsoft\Edge\User Data\*\Code Cache'
                'AppData\Local\Microsoft\Edge\User Data\*\GPUCache') }
        @{ Label = 'Chrome cache'; Kind = 'Cache'; Paths = @(
                'AppData\Local\Google\Chrome\User Data\*\Cache'
                'AppData\Local\Google\Chrome\User Data\*\Code Cache'
                'AppData\Local\Google\Chrome\User Data\*\GPUCache') }
        @{ Label = 'Firefox cache'; Kind = 'Cache'; Paths = @('AppData\Local\Mozilla\Firefox\Profiles\*\cache2') }
        @{ Label = 'Teams cache'; Kind = 'Cache'; Paths = @(
                'AppData\Roaming\Microsoft\Teams\Cache'
                'AppData\Roaming\Microsoft\Teams\Code Cache'
                'AppData\Roaming\Microsoft\Teams\GPUCache'
                'AppData\Roaming\Microsoft\Teams\tmp'
                'AppData\Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView\*\Cache'
                'AppData\Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView\*\Code Cache'
                'AppData\Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView\*\GPUCache') }
        @{ Label = 'Error reports'; Kind = 'All'; Paths = @(
                'AppData\Local\Microsoft\Windows\WER\ReportArchive'
                'AppData\Local\Microsoft\Windows\WER\ReportQueue') }
        @{ Label = 'Crash dumps'; Kind = 'All'; Paths = @('AppData\Local\CrashDumps') }
        # <drive>:\$Recycle.Bin\<SID> on every fixed drive
        @{ Label = 'Recycle bin'; Kind = 'Recycle'; Browse = $false; RecycleBin = $true }
    )

    Protected = @{
        # Never entered, in any profile.
        UserFolders = @('Desktop', 'Documents', 'Downloads', 'Pictures', 'Music', 'Videos', 'Favorites',
            'Contacts', 'Links', 'Saved Games', 'Searches', 'OneDrive*')
        # A line that takes everything below a folder may never sit on one of
        # these, or above one. The profiles and their AppData folders are added.
        Roots = @('%SystemRoot%', '%ProgramFiles%', '%ProgramFiles(x86)%', '%ProgramData%')
    }

    Exchange = @{
        SetupKey   = 'HKLM:\SOFTWARE\Microsoft\ExchangeServer\v15\Setup'   # value MsiInstallPath
        LogFolder  = 'Logging'                                             # below the install path
        IisConfig  = '%SystemRoot%\System32\inetsrv\config\applicationHost.config'
        IisDefault = '%SystemDrive%\inetpub\logs\LogFiles'
        # The databases and their transaction logs are found in Active
        # Directory (where Get-MailboxDatabase reads EdbFilePath and
        # LogFolderPath from). Their folders are never entered. If they cannot
        # be found, or one database names no folder at all, there is no
        # Exchange line.
        DbFilter   = '(|(objectClass=msExchPrivateMDB)(objectClass=msExchPublicMDB))'
        DbFile     = 'msExchEDBFile'
        DbLog      = 'msExchESEParamLogFilePath'
        DbSystem   = 'msExchESEParamSystemPath'
    }
}

# The ages a scan counts for, in days. Index 1 is the floor.
$NcAges = [double[]](0, $NcRules.FloorDays, 7, 30)

# ============================================================================
# Part 3: the walk. The one place that decides which files count and which
# files go. Scan counts, List names and Purge removes; all three walk the same
# way and apply the same rules, so what the screen shows is what a purge takes.
# It runs in background threads and gets everything it needs as parameters.
#
# A purge never trusts a path twice. A user owns their own Temp and can swap a
# folder for a link between the moment nclean looks and the moment it purges.
# So NcNative.Purge opens the file or folder itself (the link, never its
# target), asks Windows through that handle where the object really is, and
# removes that same object only if it is exactly where its path says, counted
# from the line's anchor. Every folder from the drive root to the anchor
# must be a real folder and is held open for the walk. The purge handle also
# supplies the file's times: a file written to since it was counted, or younger
# than the age rule, stays. In a recycle bin the age comes from the $I file.
# ============================================================================

$NcNativeSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class NcNative
{
    [StructLayout(LayoutKind.Sequential)]
    struct BasicInfo { public long Created, Accessed, Written, Changed; public uint Attributes; }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern uint GetFinalPathNameByHandleW(SafeFileHandle handle, StringBuilder path, uint size, uint flags);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandleEx(SafeFileHandle handle, int kind, out BasicInfo info, uint size);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetFileInformationByHandle(SafeFileHandle handle, int kind, ref BasicInfo info, uint size);

    [DllImport("kernel32.dll", SetLastError = true, EntryPoint = "SetFileInformationByHandle")]
    static extern bool SetDisposition(SafeFileHandle handle, int kind, ref byte delete, uint size);

    [StructLayout(LayoutKind.Sequential)]
    struct UnicodeString { public ushort Length, Capacity; public IntPtr Buffer; }

    [StructLayout(LayoutKind.Sequential)]
    struct ObjectAttributes
    {
        public int Length;
        public IntPtr Root, Name;
        public uint Attributes;
        public IntPtr Security, QualityOfService;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct IoStatus { public IntPtr Status, Information; }

    [DllImport("ntdll.dll")]
    static extern int NtOpenFile(out SafeFileHandle handle, uint access, ref ObjectAttributes attributes,
        out IoStatus status, uint share, uint options);

    const uint Folders = 0x02000000;     // FILE_FLAG_BACKUP_SEMANTICS: folders can be opened too
    const uint TheLink = 0x00200000;     // FILE_FLAG_OPEN_REPARSE_POINT: open a link itself, not its target
    const uint ShareRead = 1, ShareWrite = 2, SharePurge = 4;
    const uint ShareAll = ShareRead | ShareWrite | SharePurge;
    static readonly uint InfoSize = (uint)Marshal.SizeOf(typeof(BasicInfo));

    static SafeFileHandle OpenChild(SafeFileHandle parent, string name)
    {
        var text = new UnicodeString { Length = (ushort)(name.Length * 2), Capacity = (ushort)((name.Length + 1) * 2) };
        IntPtr nativeName = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(UnicodeString)));
        try
        {
            text.Buffer = Marshal.StringToHGlobalUni(name);
            Marshal.StructureToPtr(text, nativeName, false);
            var attrs = new ObjectAttributes { Length = Marshal.SizeOf(typeof(ObjectAttributes)),
                Root = parent.DangerousGetHandle(), Name = nativeName, Attributes = 0x40 }; // OBJ_CASE_INSENSITIVE
            // FILE_OPEN_REPARSE_POINT: inspect this component without following it.
            int status = NtOpenFile(out SafeFileHandle child, 0x80, ref attrs, out IoStatus io, ShareRead | ShareWrite, TheLink);
            if (status >= 0) return child;
            if (child != null) child.Dispose();
            return null;
        }
        finally
        {
            Marshal.FreeHGlobal(text.Buffer);
            Marshal.FreeHGlobal(nativeName);
        }
    }

    static string Final(SafeFileHandle handle)
    {
        var sb = new StringBuilder(1024);
        uint n = GetFinalPathNameByHandleW(handle, sb, (uint)sb.Capacity, 1);     // 1: \\?\Volume{...}\path, normalized
        if (n > sb.Capacity)
        {
            sb = new StringBuilder((int)n + 1);
            n = GetFinalPathNameByHandleW(handle, sb, (uint)sb.Capacity, 1);
        }
        if (n == 0 || n > sb.Capacity) return null;
        return sb.ToString().TrimEnd('\\');
    }

    public sealed class Anchor : IDisposable
    {
        readonly List<SafeFileHandle> parents = new List<SafeFileHandle>();
        public string Path { get; private set; }
        public string Problem { get; private set; }

        internal Anchor(string path)
        {
            // Open and hold each parent before opening its child. No parent
            // can be renamed or removed while the walk uses this anchor.
            if (path.Length < 3 || path[1] != ':' || path[2] != '\\')
            {
                Problem = "its anchor is not on a local drive: " + path;
                return;
            }
            try
            {
                string part = path.Substring(0, 3);
                if (!CheckPart(part, CreateFileW(@"\\?\" + part, 0x80, ShareRead | ShareWrite, IntPtr.Zero, 3, Folders | TheLink, IntPtr.Zero))) return;
                foreach (string name in path.Substring(3).Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries))
                {
                    part = part.TrimEnd('\\') + "\\" + name;
                    if (!CheckPart(part, OpenChild(parents[parents.Count - 1], name))) return;
                }
                Path = Final(parents[parents.Count - 1]);
                if (Path == null) Problem = "its anchor cannot be resolved: " + path;
            }
            finally
            {
                if (Path == null) Dispose();
            }
        }

        bool CheckPart(string part, SafeFileHandle handle)
        {
            if (handle != null) parents.Add(handle);
            BasicInfo info;
            if (handle == null || handle.IsInvalid || !GetFileInformationByHandleEx(handle, 0, out info, InfoSize))
            {
                Problem = "its anchor cannot be checked at " + part;
                return false;
            }
            if ((info.Attributes & 0x400) != 0)
            {
                Problem = "a link at or above its anchor: " + part;
                return false;
            }
            if ((info.Attributes & 0x10) != 0) return true;
            Problem = "its anchor is not a folder at " + part;
            return false;
        }

        public void Dispose()
        {
            for (int i = parents.Count - 1; i >= 0; i--) parents[i].Dispose();
            parents.Clear();
        }
    }

    public static Anchor OpenAnchor(string path) { return new Anchor(path); }

    public static string FinalPath(string path)
    {
        using (var anchor = OpenAnchor(path)) { return anchor.Path; }
    }

    // Resolve an Exchange exclusion even when AD names it through a mount point.
    // This path is only used to exclude objects, never as a purge anchor.
    public static string ExcludedDirectory(string path)
    {
        string extended = path.StartsWith(@"\\?\") ? path : path.StartsWith(@"\\") ? @"\\?\UNC\" + path.Substring(2) : @"\\?\" + path;
        using (var handle = CreateFileW(extended, 0x80, ShareAll, IntPtr.Zero, 3, Folders, IntPtr.Zero))
        {
            return handle.IsInvalid ? null : Final(handle);
        }
    }

    // Opens the file or folder itself, checks through the handle that it is where its path says
    // and, for a file, that it was not written to after notAfter (a FILETIME), and removes that
    // same object. A folder goes only when it is empty.
    // 0 purged, 1 gone already, 2 in use, 3 no access, 4 not where its path says, 5 failed,
    // 6 folder not empty, 7 written to since it was counted
    public static int Purge(string path, string expected, bool folder, long notAfter)
    {
        // DELETE | FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES
        uint share = folder ? ShareAll : ShareRead | SharePurge;
        using (var handle = CreateFileW(@"\\?\" + path, 0x10000 | 0x80 | 0x100, share, IntPtr.Zero, 3, Folders | TheLink, IntPtr.Zero))
        {
            if (handle.IsInvalid)
            {
                int e = Marshal.GetLastWin32Error();
                return e == 2 || e == 3 ? 1 : e == 32 ? 2 : e == 5 ? 3 : 5;
            }
            BasicInfo info;
            if (!GetFileInformationByHandleEx(handle, 0, out info, InfoSize)) return 5;
            if ((info.Attributes & 0x400) != 0) return 4;                    // a link
            if (((info.Attributes & 0x10) != 0) != folder) return 4;         // a folder where a file was, or the other way round
            string final = Final(handle);
            if (final == null || !string.Equals(final, expected, StringComparison.OrdinalIgnoreCase)) return 4;
            if (!folder && Math.Max(info.Created, info.Written) > notAfter) return 7;

            bool readOnly = (info.Attributes & 1) != 0;                      // an attribute, not a lock: cleared for the purge
            if (readOnly)
            {
                var clear = new BasicInfo();
                clear.Attributes = info.Attributes & ~1u;
                if (clear.Attributes == 0) clear.Attributes = 0x80;          // 0 would mean "leave as it is"
                if (!SetFileInformationByHandle(handle, 0, ref clear, InfoSize)) return 3;
            }
            byte yes = 1;
            if (SetDisposition(handle, 4, ref yes, 1)) return 0;             // gone when this handle closes
            int error = Marshal.GetLastWin32Error();
            if (readOnly)
            {
                var back = new BasicInfo();
                back.Attributes = info.Attributes;
                SetFileInformationByHandle(handle, 0, ref back, InfoSize);
            }
            return error == 145 ? 6 : error == 32 ? 2 : error == 5 ? 3 : 5;
        }
    }
}
'@

function Initialize-NcNative {
    if (-not ('NcNative' -as [type])) { Add-Type -TypeDefinition $NcNativeSource -ErrorAction Stop }
}

function Invoke-NcWalk {
    param(
        [string]$Path,          # a folder, or one file with -IsFile
        [bool]$IsFile,
        [hashtable]$Rule,       # one of the Kinds, plus Prune
        [string]$Anchor,        # nothing between this folder and Path may be a link
        [string]$Mode,          # Scan | List | Purge
        [double]$MinAgeDays,    # List and Purge: only files at least this old
        [double[]]$Ages,        # Scan: the ages to count for
        [bool]$KeepRoot,        # Purge: the folder itself stays even when empty
        [hashtable]$Guard,      # Above, Inside, Exclude (lists of paths) and Deny (a set)
        [hashtable]$Out,        # the result, shared with the screen
        [hashtable]$Ctl,        # Cancel
        [datetime]$CountedAt    # Purge: when the line was counted; a file written to after that stays
    )
    $ci = [System.StringComparison]::OrdinalIgnoreCase
    $moved = 'not where its path says (a link)'
    $within = { param($child, $parent) $child.Equals($parent, $ci) -or $child.StartsWith($parent.TrimEnd('\') + '\', $ci) }
    $anchorHandle = $null
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }

        # --- may this place be walked at all? ---
        $refuse = $null
        if ($Rule.Recurse -and -not $Rule.Ext -and -not $IsFile) {
            if ($full.Length -le 3) { $refuse = 'a whole drive' }
            foreach ($p in $Guard.Above) { if (& $within $p $full) { $refuse = 'it holds ' + $p } }
        }
        foreach ($p in $Guard.Inside) { if (& $within $full $p) { $refuse = 'user data' } }
        foreach ($p in $Guard.Exclude) { if (& $within $full $p) { $refuse = 'a mail database' } }
        $anchorPath = [System.IO.Path]::GetFullPath($Anchor)
        $stop = $anchorPath.TrimEnd('\')
        $linkAt = $null
        if (-not $refuse -and -not (& $within $full $stop)) { $refuse = 'outside its line' }
        if (-not $refuse) {
            $anchorHandle = [NcNative]::OpenAnchor($anchorPath)
            $refuse = $anchorHandle.Problem
        }
        if (-not $refuse) {
            $actual = $anchorHandle.Path + $full.Substring($stop.Length).TrimEnd('\')
            foreach ($p in $Guard.PhysicalExclude) { if (& $within $actual $p) { $refuse = 'a mail database' } }
        }
        if (-not $refuse) {
            $probe = $stop
            foreach ($name in $full.Substring($stop.Length).Split('\', [StringSplitOptions]::RemoveEmptyEntries)) {
                $probe += '\' + $name
                if (([int][System.IO.File]::GetAttributes($probe) -band 0x400) -ne 0) { $refuse = 'a link: ' + $probe; $linkAt = $probe; break }
            }
        }
        if ($refuse) {
            if ($Mode -eq 'Scan') { $Out.Error = 'left alone: ' + $refuse; $Out.State = 'done' }
            else {
                if ($linkAt) { [void]$Out.SkipList.Add($moved + ': ' + $linkAt) }
                else { [void]$Out.SkipList.Add('left alone, ' + $refuse + ': ' + $full) }
                if ($Mode -eq 'Purge') { $Out.Skipped = [long]$Out.Skipped + 1 }
            }
            return
        }
        $anchorFinal = $anchorHandle.Path

        $now = [DateTime]::UtcNow
        # Purge: a file must not have been written to after these, read through its own handle
        $counted = $now
        if ($CountedAt -gt [datetime]::MinValue -and $CountedAt.ToUniversalTime() -lt $now) { $counted = $CountedAt.ToUniversalTime() }
        $cutBin = $counted.ToFileTimeUtc()                                            # recycle bin: age from $I
        $cutFile = [Math]::Min($cutBin, $now.AddDays(-$MinAgeDays).ToFileTimeUtc())   # everything else: the age rule too
        $buckets = 0
        if ($Ages) { $buckets = $Ages.Length }
        $num = [long[]]::new($buckets)
        $byt = [long[]]::new($buckets)
        $ext = $null
        if ($Rule.Ext) { $ext = [System.Collections.Generic.HashSet[string]]::new([string[]]$Rule.Ext, [System.StringComparer]::OrdinalIgnoreCase) }
        $opts = [System.IO.EnumerationOptions]::new()
        $opts.RecurseSubdirectories = $false
        $opts.IgnoreInaccessible = $false
        $opts.AttributesToSkip = [System.IO.FileAttributes]::None   # links are seen, so a purge can name them; never followed or purged
        $deny = $Guard.Deny
        $work = [System.Collections.Generic.Stack[object]]::new()
        $emptied = [System.Collections.Generic.List[object]]::new()     # folder, and how old it was before the purge
        $later = [System.Collections.Generic.List[object]]::new()       # recycle bin: $I files, for after their $R
        $notes = @{ 1 = $null; 2 = 'in use'; 3 = 'no access'; 4 = $moved; 5 = 'failed'; 7 = 'written to since it was counted' }
        $tick = 0
        if ($IsFile) { $work.Push(@('', -1.0, 0.0)) }
        else {
            # a folder's age is the newer of created and last written, taken before the purge touches it
            $root = [System.IO.DirectoryInfo]::new($full)
            $stamp = $root.LastWriteTimeUtc
            if ($root.CreationTimeUtc -gt $stamp) { $stamp = $root.CreationTimeUtc }
            $work.Push(@($full, -1.0, ($now - $stamp).TotalDays))
        }

        while ($work.Count -gt 0) {
            if ($Ctl.Cancel) { break }
            $item = $work.Pop()
            $dir = [string]$item[0]
            $over = [double]$item[1]     # a recycle-bin age handed down from the top level, or -1; item 2 is the folder's own age
            $atRoot = $false
            if ($IsFile) {
                $one = [System.IO.FileInfo]::new($full)
                if (-not $one.Exists) { break }
                $entries = @($one)
                $siblings = $entries
                if ($Rule.Ese) { $siblings = @($one.Directory.EnumerateFileSystemInfos('*', $opts)) }
            } else {
                $atRoot = $dir.Length -eq $full.Length
                if (-not $atRoot) {
                    # user data, a mail database, or a folder this line leaves out
                    if ($deny.Contains($dir)) { continue }
                    if ($Guard.PhysicalExclude -and $Guard.PhysicalExclude.Contains($anchorFinal + $dir.Substring($stop.Length))) { continue }
                    $pruned = $false
                    if ($Rule.Prune) { foreach ($p in $Rule.Prune) { if ($dir.Equals($p, $ci)) { $pruned = $true; break } } }
                    if ($pruned) { continue }
                }
                try { $entries = @([System.IO.DirectoryInfo]::new($dir).EnumerateFileSystemInfos('*', $opts)) }
                catch [System.IO.DirectoryNotFoundException] { continue }
                catch {
                    $Out.Denied = [long]$Out.Denied + 1
                    if ($Mode -eq 'Purge') {
                        $Out.Skipped = [long]$Out.Skipped + 1
                        if ($Out.SkipList.Count -lt $Out.Cap) { [void]$Out.SkipList.Add('no access: ' + $dir) }
                    }
                    continue
                }
                $siblings = $entries
            }

            # A folder with database files in it is skipped whole, with everything below.
            if ($Rule.Ese) {
                $database = $false
                foreach ($s in $siblings) { if ($Rule.Ese -contains $s.Extension) { $database = $true; break } }
                if ($database) { $Out.Guarded = [long]$Out.Guarded + 1; continue }
            }

            # Recycle bin: $Ixxx holds when $Rxxx was thrown away; that is its age.
            $born = $null
            if ($Rule.Recycle -and $atRoot) {
                $born = @{}
                foreach ($s in $entries) {
                    $n = $s.Name
                    if ($n.Length -gt 2 -and $n.StartsWith('$I', $ci) -and ([int]$s.Attributes -band 0x410) -eq 0) {
                        $born[$n.Substring(2)] = ($now - $s.CreationTimeUtc).TotalDays
                    }
                }
            }

            if ($Mode -eq 'Purge' -and $Rule.RemoveDirs -and -not $IsFile -and (-not $atRoot -or -not $KeepRoot)) { $emptied.Add([pscustomobject]@{ Path = $dir; Age = [double]$item[2] }) }

            foreach ($e in $entries) {
                if (([int]$e.Attributes -band 0x400) -ne 0) {
                    # a link: never followed, never purged; a purge names it
                    if ($Mode -eq 'Purge') {
                        $Out.Skipped = [long]$Out.Skipped + 1
                        if ($Out.SkipList.Count -lt $Out.Cap) { [void]$Out.SkipList.Add($moved + ': ' + $e.FullName) }
                    }
                    continue
                }
                $o = $over
                if ($born) {
                    $n = $e.Name
                    if ($n.Length -gt 2 -and ($n.StartsWith('$I', $ci) -or $n.StartsWith('$R', $ci))) {
                        $b = $born[$n.Substring(2)]
                        if ($null -ne $b) { $o = [double]$b }
                    }
                }
                if (([int]$e.Attributes -band 16) -ne 0) {
                    if ($Rule.Recurse) {
                        $stamp = $e.LastWriteTimeUtc
                        if ($e.CreationTimeUtc -gt $stamp) { $stamp = $e.CreationTimeUtc }
                        $work.Push(@($e.FullName, $o, ($now - $stamp).TotalDays))
                    }
                    continue
                }
                if ($atRoot -and $Rule.Keep -and ($Rule.Keep -contains $e.Name)) { continue }
                if ($ext -and -not $ext.Contains($e.Extension)) { continue }

                # Age: the newer of written and created, so a file copied here today is young.
                if ($o -ge 0) { $age = $o }
                else {
                    $stamp = $e.LastWriteTimeUtc
                    if ($e.CreationTimeUtc -gt $stamp) { $stamp = $e.CreationTimeUtc }
                    $age = ($now - $stamp).TotalDays
                    if ($age -lt 0) { $age = 0 }
                }
                $len = $e.Length

                if ($Mode -eq 'Scan') {
                    for ($i = 0; $i -lt $buckets; $i++) {
                        if ($age -ge $Ages[$i]) { $num[$i]++; $byt[$i] += $len } else { break }
                    }
                    $tick++
                    if ($tick -ge 400) { $tick = 0; $Out.N = $num.Clone(); $Out.B = $byt.Clone() }
                    continue
                }
                if ($age -lt $MinAgeDays) { continue }
                if ($Mode -eq 'List') {
                    $Out.Files = [long]$Out.Files + 1
                    $Out.Size = [long]$Out.Size + $len
                    if ($Out.Lines.Count -lt $Out.Cap) { [void]$Out.Lines.Add(@($len, $age, $e.FullName)) }
                    continue
                }

                # --- Purge ---
                $p = $e.FullName
                if ($born -and $e.Name.StartsWith('$I', $ci)) {
                    # the note of a thrown-away file goes only after the file itself is gone
                    $later.Add(@($p, $len, $e.Name.Substring(2)))
                    continue
                }
                $cut = $cutFile
                if ($o -ge 0) { $cut = $cutBin }
                $code = [NcNative]::Purge($p, $anchorFinal + $p.Substring($stop.Length), $false, $cut)
                if ($code -eq 0) {
                    $Out.Files = [long]$Out.Files + 1
                    $Out.Size = [long]$Out.Size + $len
                    if ($null -ne $Out.PurgedList) { [void]$Out.PurgedList.Add(@($len, $p)) }
                } elseif ($code -ne 1) {
                    $Out.Skipped = [long]$Out.Skipped + 1
                    $Out.SkippedSize = [long]$Out.SkippedSize + $len
                    if ($Out.SkipList.Count -lt $Out.Cap) { [void]$Out.SkipList.Add($notes[$code] + ': ' + $p) }
                }
            }
        }

        # Folders the purge left empty go too, deepest first. Never recursive:
        # a folder that still holds anything stays. A folder that was created
        # or written to within the age rule stays as well.
        if ($Mode -eq 'Purge' -and -not $Ctl.Cancel) {
            foreach ($d in @($emptied | Sort-Object -Property { $_.Path.Length } -Descending)) {
                if (-not $Rule.Recycle -and $MinAgeDays -gt 0 -and $d.Age -lt $MinAgeDays) { continue }
                $dp = [string]$d.Path
                if ([NcNative]::Purge($dp, $anchorFinal + $dp.Substring($stop.Length), $true, [long]::MaxValue) -eq 0) { $Out.Dirs = [long]$Out.Dirs + 1 }
            }
            foreach ($i in $later) {
                $kept = $full + '\$R' + $i[2]
                if ([System.IO.File]::Exists($kept) -or [System.IO.Directory]::Exists($kept)) { continue }
                $ip = [string]$i[0]
                $code = [NcNative]::Purge($ip, $anchorFinal + $ip.Substring($stop.Length), $false, $cutBin)
                if ($code -eq 0) {
                    $Out.Files = [long]$Out.Files + 1
                    $Out.Size = [long]$Out.Size + [long]$i[1]
                    if ($null -ne $Out.PurgedList) { [void]$Out.PurgedList.Add(@([long]$i[1], $ip)) }
                } elseif ($code -ne 1) {
                    $Out.Skipped = [long]$Out.Skipped + 1
                    $Out.SkippedSize = [long]$Out.SkippedSize + [long]$i[1]
                    if ($Out.SkipList.Count -lt $Out.Cap) { [void]$Out.SkipList.Add($notes[$code] + ': ' + $ip) }
                }
            }
        }
        if ($Mode -eq 'Scan') { $Out.N = $num; $Out.B = $byt; $Out.State = 'done' }
    }
    catch [System.IO.FileNotFoundException] { if ($Mode -eq 'Scan') { $Out.State = 'done' } }
    catch [System.IO.DirectoryNotFoundException] { if ($Mode -eq 'Scan') { $Out.State = 'done' } }
    catch {
        if ($Mode -eq 'Scan') { $Out.Error = $_.Exception.Message; $Out.State = 'done' }
        else {
            [void]$Out.SkipList.Add('failed: ' + $Path + ': ' + $_.Exception.Message)
            if ($Mode -eq 'Purge') { $Out.Skipped = [long]$Out.Skipped + 1 }
        }
    }
    finally {
        if ($anchorHandle) { $anchorHandle.Dispose() }
    }
}

# ============================================================================
# Part 4: the lines. Builds the tree the screen shows from the rules.
# ============================================================================

$S = @{
    NextId = 0; Jobs = [System.Collections.Generic.List[object]]::new()
    Sel = @{}; Partial = @{}; Age = 0; Msg = ''; MsgStyle = 'Hint'; Quit = $false
    Prev = @(); W = 0; H = 0; Notes = @()
    WalkSource = ${function:Invoke-NcWalk}.ToString()
    Threads = [Math]::Max(2, [Math]::Min(8, [Environment]::ProcessorCount))
    Inv = [System.Globalization.CultureInfo]::InvariantCulture
}
$S.ListOpts = [System.IO.EnumerationOptions]::new()
$S.ListOpts.AttributesToSkip = [System.IO.FileAttributes]::ReparsePoint
$S.ListOpts.IgnoreInaccessible = $true

function Expand-NcPath([string]$Text) { [Environment]::ExpandEnvironmentVariables($Text) }

function New-NcOut {
    # Started: when the counting began; a purge keeps files written to after it
    @{ State = 'wait'; N = [long[]]::new($NcAges.Length); B = [long[]]::new($NcAges.Length); Denied = 0L; Guarded = 0L; Error = $null
        Started = [DateTime]::UtcNow }
}

function New-NcReport([bool]$KeepPurged) {
    $r = @{ State = 'wait'; Files = 0L; Size = 0L; Skipped = 0L; SkippedSize = 0L; Dirs = 0L; Denied = 0L; Guarded = 0L; Cap = 100000
        Lines = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
        SkipList = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
        PurgedList = $null }
    if ($KeepPurged) { $r.PurgedList = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new()) }
    return $r
}

function New-NcNode {
    param([string]$Kind, [string]$Label, [string]$Path, $Parent, [string]$Style = 'Text')
    $S.NextId++
    @{ Id = $S.NextId; Kind = $Kind; Label = $Label; Path = $Path; Parent = $Parent; Style = $Style
        Rule = $null; Anchor = ''; Floor = $false; KeepRoot = $true; Browse = $true
        Children = $null; Stat = $null; Mark = ''; Sid = ''; Truncated = $false; AgeDays = 0.0 }
}

function Resolve-NcPaths([string]$Pattern) {
    # Folders that match; * stands for one folder name, and links are not followed.
    $root = [System.IO.Path]::GetPathRoot($Pattern)
    $found = @($root)
    foreach ($seg in $Pattern.Substring($root.Length).Split('\', [StringSplitOptions]::RemoveEmptyEntries)) {
        $next = @()
        foreach ($d in $found) {
            if ($seg.Contains('*')) {
                $held = $null
                try {
                    $held = [NcNative]::OpenAnchor([System.IO.Path]::GetFullPath($d))
                    if ($held.Problem) { continue }
                    foreach ($x in [System.IO.Directory]::GetDirectories($d, $seg)) {
                        if (([int][System.IO.File]::GetAttributes($x) -band 0x400) -eq 0) { $next += $x }
                    }
                } catch { }
                finally { if ($held) { $held.Dispose() } }
            } else {
                $x = [System.IO.Path]::Combine($d, $seg)
                if ([System.IO.Directory]::Exists($x)) { $next += $x }
            }
        }
        $found = $next
        if ($found.Count -eq 0) { break }
    }
    if ($found.Count -eq 1 -and $found[0] -eq $root -and -not [System.IO.Directory]::Exists($root)) { return @() }
    return $found
}

function Get-NcTail([string]$Path) {
    # the last two folder names: enough to tell the folders of one line apart
    $parts = $Path.TrimEnd('\').Split('\')
    if ($parts.Count -le 2) { return $Path }
    return $parts[$parts.Count - 2] + '\' + $parts[$parts.Count - 1]
}

function Get-NcFileStat($Info) {
    # the same age rule as the walk, for a file shown on its own line
    $stamp = $Info.LastWriteTimeUtc
    if ($Info.CreationTimeUtc -gt $stamp) { $stamp = $Info.CreationTimeUtc }
    $age = [Math]::Max(0.0, ([DateTime]::UtcNow - $stamp).TotalDays)
    $o = New-NcOut
    for ($i = 0; $i -lt $NcAges.Length; $i++) { if ($age -ge $NcAges[$i]) { $o.N[$i] = 1; $o.B[$i] = $Info.Length } }
    $o.State = 'done'
    return @($o, $age)
}

function Get-NcWalk($Node, [string]$Mode, $Out) {
    # the parameters of one walk for one line
    if ($null -eq $Out) { $Out = $Node.Stat }
    @{ Path = $Node.Path; IsFile = ($Node.Kind -eq 'File'); Rule = $Node.Rule; Anchor = $Node.Anchor; Mode = $Mode
        MinAgeDays = $NcAges[(Get-NcAgeIndex $Node)]; Ages = $NcAges; KeepRoot = $Node.KeepRoot
        Guard = $S.Guard; Out = $Out; Ctl = $S.Ctl; CountedAt = $Node.Stat.Started }
}

function Start-NcWork([object[]]$Batches, [object[]]$Outs) {
    # Each batch is walked in order on its own thread; the batches run side by side.
    if (-not $Batches -or $Batches.Count -eq 0) { return }
    $source = $S.WalkSource
    $job = $Batches | ForEach-Object -ThrottleLimit $S.Threads -AsJob -Parallel {
        ${function:Invoke-NcWalk} = $using:source
        foreach ($walk in $_) { Invoke-NcWalk @walk }
    }
    $S.Jobs.Add(@{ Job = $job; Outs = $Outs })
    return $job
}

function Update-NcJobs {
    # true while anything is still being counted
    for ($i = $S.Jobs.Count - 1; $i -ge 0; $i--) {
        $j = $S.Jobs[$i]
        if ($j.Job.State -eq 'Running' -or $j.Job.State -eq 'NotStarted') { continue }
        foreach ($o in $j.Outs) {
            if ($o.State -ne 'done') {
                if ($o.ContainsKey('Error') -and -not $o.Error -and $j.Job.State -ne 'Completed') { $o.Error = 'not counted' }
                $o.State = 'done'
            }
        }
        Remove-Job -Job $j.Job -Force -ErrorAction SilentlyContinue
        $S.Jobs.RemoveAt($i)
    }
    return $S.Jobs.Count -gt 0
}

function Get-NcActive {
    # who is here right now: SIDs with a session, and SIDs whose profile is loaded
    $active = @{ Session = @{}; Loaded = @{} }
    foreach ($k in [Microsoft.Win32.Registry]::Users.GetSubKeyNames()) { $active.Loaded[$k] = $true }
    try {
        $names = @{}
        foreach ($p in Get-Process -IncludeUserName -ErrorAction SilentlyContinue) {
            if ($p.SessionId -gt 0 -and $p.UserName) { $names[$p.UserName] = $true }
        }
        foreach ($n in $names.Keys) {
            try { $active.Session[([Security.Principal.NTAccount]$n).Translate([Security.Principal.SecurityIdentifier]).Value] = $true } catch { }
        }
    } catch { }
    return $active
}

function Get-NcMark($Active, [string]$Sid) {
    if ($Active.Session[$Sid]) { return 'logged on' }
    if ($Active.Loaded[$Sid]) { return 'profile in use' }
    return ''
}

function Set-NcFloor($Node) {
    $Node.Floor = $true
    if ($Node.Children) { foreach ($c in $Node.Children) { Set-NcFloor $c } }
}

function Update-NcLoggedOn {
    # Before a purge: someone may have logged on since the count. Their files
    # younger than a day stay. Returns the names of those users.
    $active = Get-NcActive
    $arrived = @()
    foreach ($n in $S.Root.Children) {
        if (-not $n.Sid) { continue }
        $mark = Get-NcMark $active $n.Sid
        if (-not $mark) { continue }       # someone who left keeps mark and floor until the next count
        if (-not $n.Floor) { Set-NcFloor $n; $arrived += $n.Label }
        $n.Mark = $mark
    }
    return $arrived
}

function Get-NcProfiles {
    # the user profiles of this machine, with who is logged on
    $active = Get-NcActive
    $list = @()
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
    foreach ($k in Get-ChildItem -LiteralPath $key -ErrorAction SilentlyContinue) {
        $sid = $k.PSChildName
        if ($sid -notmatch '^S-1-(5-21|12-1)(-\d+)+$') { continue }
        $dir = [string](Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue).ProfileImagePath
        if (-not $dir -or -not [System.IO.Directory]::Exists($dir)) { continue }
        $dir = [System.IO.Path]::GetFullPath($dir).TrimEnd('\')
        $name = Get-NcAccount $sid
        if (-not $name) { $name = (Split-Path -Leaf $dir) + ' (account gone)' }
        $list += @{ Sid = $sid; Dir = $dir; Name = $name; Mark = (Get-NcMark $active $sid) }
    }
    return $list | Sort-Object { $_.Name }
}

function Get-NcAccount([string]$Sid) {
    try {
        $name = ([Security.Principal.SecurityIdentifier]$Sid).Translate([Security.Principal.NTAccount]).Value
        $local = $env:COMPUTERNAME + '\'
        if ($name.StartsWith($local, [StringComparison]::OrdinalIgnoreCase)) { $name = $name.Substring($local.Length) }
        return $name
    } catch { return $null }
}

function Get-NcDbPath([string]$Path) {
    if (-not $Path -or -not [System.IO.Path]::IsPathFullyQualified($Path)) { return $null }
    $Path = $Path.Replace('/', '\')
    if ($Path -match '^\\\\\?\\[A-Za-z]:\\') { $Path = $Path.Substring(4) }
    try { return [System.IO.Path]::GetFullPath($Path) } catch { return $null }
}

function Get-NcDbFolders($Properties, [ref]$LogKnown) {
    # The log path is mandatory. Keep every other known database folder as well.
    $folders = @()
    $log = Get-NcDbPath ([string]($Properties[$NcRules.Exchange.DbLog.ToLowerInvariant()] | Select-Object -First 1))
    if ($LogKnown) { $LogKnown.Value = [bool]$log }
    $edb = Get-NcDbPath ([string]($Properties[$NcRules.Exchange.DbFile.ToLowerInvariant()] | Select-Object -First 1))
    if ($edb) {
        $d = [System.IO.Path]::GetDirectoryName($edb)
        if ($d) { $folders += $d }
    }
    if ($log) { $folders += $log }
    $system = Get-NcDbPath ([string]($Properties[$NcRules.Exchange.DbSystem.ToLowerInvariant()] | Select-Object -First 1))
    if ($system) { $folders += $system }
    return $folders | ForEach-Object { if ($_.Length -gt 3) { $_.TrimEnd('\') } else { $_ } }
}

function Get-NcDbExclusions($Hits) {
    $folders = @{}
    $count = 0
    $missingLogs = 0
    foreach ($hit in $Hits) {
        $count++
        $logKnown = $false
        foreach ($f in @(Get-NcDbFolders $hit.Properties ([ref]$logKnown))) { $folders[$f] = $true }
        if (-not $logKnown) { $missingLogs++ }
    }
    return @{ Known = ($count -gt 0 -and $missingLogs -eq 0); Databases = @($folders.Keys) }
}

function Get-NcExchange {
    # $null without Exchange; otherwise Known says whether the databases were found
    $setup = Get-ItemProperty -LiteralPath $NcRules.Exchange.SetupKey -ErrorAction SilentlyContinue
    if (-not $setup -or -not $setup.MsiInstallPath) { return $null }
    $x = @{ Known = $false; Logging = [System.IO.Path]::Combine(([string]$setup.MsiInstallPath).TrimEnd('\'), $NcRules.Exchange.LogFolder)
        Databases = @(); Iis = @() }
    try {
        $config = [string]([adsi]'LDAP://RootDSE').configurationNamingContext
        if ($config) {
            $searcher = [System.DirectoryServices.DirectorySearcher]::new([adsi]('LDAP://CN=Microsoft Exchange,CN=Services,' + $config))
            $searcher.Filter = $NcRules.Exchange.DbFilter
            $searcher.PageSize = 500
            foreach ($a in @($NcRules.Exchange.DbFile, $NcRules.Exchange.DbLog, $NcRules.Exchange.DbSystem)) { [void]$searcher.PropertiesToLoad.Add($a) }
            $hits = $null
            try {
                $hits = $searcher.FindAll()
                $db = Get-NcDbExclusions $hits
                $x.Known = $db.Known
                $x.Databases = $db.Databases
            } finally {
                if ($null -ne $hits) { $hits.Dispose() }
                $searcher.Dispose()
            }
        }
    } catch { $x.Known = $false }
    $dirs = @{}
    try {
        $xml = [xml](Get-Content -LiteralPath (Expand-NcPath $NcRules.Exchange.IisConfig) -Raw -ErrorAction Stop)
        $sites = $xml.configuration.'system.applicationHost'.sites
        $default = [string]$sites.siteDefaults.logFile.directory
        if (-not $default) { $default = $NcRules.Exchange.IisDefault }
        foreach ($site in @($sites.site)) {
            $d = [string]$site.logFile.directory
            if (-not $d) { $d = $default }
            $dirs[(Expand-NcPath $d).TrimEnd('\')] = $true
        }
    } catch { }
    if ($dirs.Count -eq 0) { $dirs[(Expand-NcPath $NcRules.Exchange.IisDefault).TrimEnd('\')] = $true }
    $x.Iis = @($dirs.Keys | Where-Object { [System.IO.Directory]::Exists($_) } | Sort-Object)
    return $x
}

function Add-NcDir($List, $Parent, [string]$Label, [string]$Path, [hashtable]$Rule, [string]$Anchor, [bool]$Floor, [bool]$Browse, [string]$Style) {
    $n = New-NcNode -Kind 'Dir' -Label $Label -Path $Path -Parent $Parent -Style $Style
    $n.Rule = $Rule; $n.Anchor = $Anchor; $n.Floor = $Floor; $n.Browse = $Browse; $n.Stat = New-NcOut
    $List.Add($n)
    return $n
}

function Add-NcLine($List, $Parent, [hashtable]$Entry, [string]$Base, [string]$Anchor, [bool]$Floor, [string]$Style, [string[]]$Patterns) {
    # One entry of the rules becomes one line: a folder, or a group of folders.
    $parts = @($Entry)
    if ($Entry.Parts) { $parts = @($Entry.Parts) }
    $stay = $Floor -or [bool]$Entry.Floor
    $browse = $true
    if ($Entry.ContainsKey('Browse')) { $browse = [bool]$Entry.Browse }
    $made = [System.Collections.Generic.List[object]]::new()
    foreach ($part in $parts) {
        $rule = $NcRules.Kinds[$part.Kind].Clone()
        if ($part.Prune) { $rule.Prune = @($part.Prune | ForEach-Object { (Expand-NcPath $_).TrimEnd('\') }) }
        $specs = @($part.Paths)
        if ($Patterns) { $specs = $Patterns }
        foreach ($spec in $specs) {
            if (-not $spec) { continue }
            $pattern = Expand-NcPath $spec
            if ($Base) { $pattern = [System.IO.Path]::Combine($Base, $spec) }
            foreach ($p in @(Resolve-NcPaths $pattern)) {
                $linkStop = $Anchor
                if (-not $linkStop) { $linkStop = [System.IO.Path]::GetDirectoryName($p); if (-not $linkStop) { $linkStop = $p } }
                $label = Get-NcTail $p
                if ($Entry.Parts -and $part.Label) { $label = Expand-NcPath $part.Label }
                [void](Add-NcDir $made $null $label $p $rule $linkStop $stay $browse 'Text')
            }
        }
        foreach ($spec in @($part.Files)) {
            if (-not $spec) { continue }
            $info = [System.IO.FileInfo]::new((Expand-NcPath $spec))
            if (-not $info.Exists -or ([int]$info.Attributes -band 0x400) -ne 0) { continue }
            $n = New-NcNode -Kind 'File' -Label $info.Name -Path $info.FullName -Parent $null
            $n.Rule = @{ Recurse = $false; Ext = $null }; $n.Anchor = $info.DirectoryName; $n.Floor = $stay
            $stat = Get-NcFileStat $info
            $n.Stat = $stat[0]; $n.AgeDays = $stat[1]
            $made.Add($n)
        }
    }
    if ($made.Count -eq 0) { return $null }
    $label = Expand-NcPath $Entry.Label
    if ($made.Count -eq 1 -and -not $Entry.Parts) {
        $line = $made[0]
        $line.Label = $label
    } else {
        $line = New-NcNode -Kind 'Group' -Label $label -Path '' -Parent $Parent
        $line.Floor = $stay
        $line.Children = $made
        foreach ($m in $made) { $m.Parent = $line }
    }
    $line.Parent = $Parent
    $line.Style = $Style
    $List.Add($line)
    return $line
}

function Get-NcLeaves($Node, $Into) {
    # the folders and files a line stands for
    if ($Node.Kind -eq 'Group') { foreach ($c in $Node.Children) { Get-NcLeaves $c $Into } }
    else { $Into.Add($Node) }
}

function Build-NcTree {
    $S.Ctl = @{ Cancel = $false }
    $S.Notes = @()
    $profiles = @(Get-NcProfiles)
    $exchange = Get-NcExchange

    # --- where nclean never goes ---
    $above = [System.Collections.Generic.List[string]]::new()
    $inside = [System.Collections.Generic.List[string]]::new()
    foreach ($p in $NcRules.Protected.Roots) { $x = Expand-NcPath $p; if ($x -and -not $x.Contains('%')) { $above.Add($x.TrimEnd('\')) } }
    $profileList = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue
    $homes = @($profiles | ForEach-Object { $_.Dir })
    foreach ($extra in @($profileList.ProfilesDirectory)) { if ($extra) { $above.Add((Expand-NcPath $extra).TrimEnd('\')) } }
    foreach ($extra in @($profileList.Default, $profileList.Public, $env:PUBLIC)) {
        if ($extra) { $inside.Add((Expand-NcPath $extra).TrimEnd('\')) }
    }
    foreach ($h in $homes) {
        foreach ($sub in @('', '\AppData', '\AppData\Local', '\AppData\LocalLow', '\AppData\Roaming')) { $above.Add($h + $sub) }
        foreach ($name in $NcRules.Protected.UserFolders) {
            if ($name.Contains('*')) {
                try { foreach ($d in [System.IO.Directory]::GetDirectories($h, $name)) { $inside.Add($d) } } catch { }
            } else { $inside.Add($h + '\' + $name) }
        }
    }
    $exclude = @()
    if ($exchange) { $exclude = @($exchange.Databases) }
    $deny = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $physical = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $inside) { [void]$deny.Add($p) }
    foreach ($p in $exclude) {
        [void]$deny.Add($p)
        $resolved = [NcNative]::ExcludedDirectory($p)
        if ($resolved) { [void]$physical.Add($resolved) }
    }
    $S.Guard = @{ Above = $above.ToArray(); Inside = $inside.ToArray(); Exclude = $exclude; Deny = $deny; PhysicalExclude = $physical }

    $root = New-NcNode -Kind 'Group' -Label $env:COMPUTERNAME -Path '' -Parent $null
    $top = [System.Collections.Generic.List[object]]::new()
    $root.Children = $top

    # --- system lines ---
    foreach ($entry in $NcRules.System) { [void](Add-NcLine $top $root $entry '' '' $false 'Sys' $null) }

    if ($exchange) {
        if (-not $exchange.Known) {
            $S.Notes += 'Exchange is installed, but Active Directory did not provide every database log folder: no Exchange line.'
        } else {
            $line = New-NcNode -Kind 'Group' -Label 'Exchange logs' -Path '' -Parent $root -Style 'Sys'
            $line.Floor = $true
            $kids = [System.Collections.Generic.List[object]]::new()
            $line.Children = $kids
            foreach ($d in $exchange.Iis) {
                [void](Add-NcDir $kids $line ('IIS logs  ' + $d) $d $NcRules.Kinds.IisLog.Clone() ([System.IO.Path]::GetDirectoryName($d)) $true $true 'Text')
            }
            foreach ($d in @(Resolve-NcPaths ($exchange.Logging + '\*')) | Sort-Object) {
                [void](Add-NcDir $kids $line ([System.IO.Path]::GetFileName($d)) $d $NcRules.Kinds.ExLog.Clone() $exchange.Logging $true $true 'Text')
            }
            if ($kids.Count -gt 0) { $top.Add($line) }
        }
    }

    # --- recycle bins, by SID, on every fixed drive ---
    $bins = @{}
    foreach ($drive in [System.IO.DriveInfo]::GetDrives()) {
        if ($drive.DriveType -ne [System.IO.DriveType]::Fixed -or -not $drive.IsReady) { continue }
        $bin = $drive.Name + '$Recycle.Bin'
        try {
            foreach ($d in [System.IO.Directory]::GetDirectories($bin)) {
                $sid = [System.IO.Path]::GetFileName($d)
                if (-not $bins.ContainsKey($sid)) { $bins[$sid] = @() }
                $bins[$sid] += $d
            }
        } catch { }
    }

    # --- one line per user ---
    foreach ($p in $profiles) {
        $user = New-NcNode -Kind 'Group' -Label $p.Name -Path $p.Dir -Parent $root -Style 'User'
        $user.Mark = $p.Mark
        $user.Sid = $p.Sid
        $user.Floor = [bool]$p.Mark
        $kids = [System.Collections.Generic.List[object]]::new()
        $user.Children = $kids
        foreach ($entry in $NcRules.User) {
            if ($entry.RecycleBin) {
                $mine = @($bins[$p.Sid])
                $bins.Remove($p.Sid)
                foreach ($b in $mine) {
                    if (-not $b) { continue }
                    $label = $entry.Label
                    if ($mine.Count -gt 1) { $label = $entry.Label + ' ' + $b.Substring(0, 2) }
                    [void](Add-NcDir $kids $user $label $b $NcRules.Kinds.Recycle.Clone() ([System.IO.Path]::GetDirectoryName($b)) $user.Floor $false 'Text')
                }
            } else {
                [void](Add-NcLine $kids $user $entry $p.Dir $p.Dir $user.Floor 'Text' $null)
            }
        }
        $top.Add($user)
    }

    # --- recycle bins nobody's profile claims ---
    if ($bins.Count -gt 0) {
        $line = New-NcNode -Kind 'Group' -Label 'Recycle bins without a profile' -Path '' -Parent $root -Style 'Sys'
        $kids = [System.Collections.Generic.List[object]]::new()
        $line.Children = $kids
        foreach ($sid in ($bins.Keys | Sort-Object)) {
            $name = Get-NcAccount $sid
            if (-not $name) { $name = $sid }
            foreach ($b in $bins[$sid]) {
                [void](Add-NcDir $kids $line ($name + '  ' + $b.Substring(0, 2)) $b $NcRules.Kinds.Recycle.Clone() ([System.IO.Path]::GetDirectoryName($b)) $false $false 'Text')
            }
        }
        $top.Add($line)
    }

    # --- count: the system folders each on their own, the profiles side by side ---
    $batches = [System.Collections.Generic.List[object]]::new()
    $outs = [System.Collections.Generic.List[object]]::new()
    foreach ($line in $top) {
        $leaves = [System.Collections.Generic.List[object]]::new()
        Get-NcLeaves $line $leaves
        $walks = @(foreach ($n in $leaves) { if ($n.Kind -eq 'Dir') { $outs.Add($n.Stat); Get-NcWalk $n 'Scan' $null } })
        if ($walks.Count -eq 0) { continue }
        if ($line.Style -eq 'User') { $batches.Add($walks) } else { foreach ($w in $walks) { $batches.Add(@($w)) } }
    }
    [void](Start-NcWork $batches.ToArray() $outs.ToArray())
    $S.Root = $root
    $S.Sel = @{}; $S.Partial = @{}
    $S.Path = [System.Collections.Generic.List[object]]::new()
    $S.Path.Add(@{ Node = $root; Cursor = 0; Top = 0 })
}

function Read-NcChildren($Node) {
    # what is in a folder, one level down; the folders get counted in the background
    $kids = [System.Collections.Generic.List[object]]::new()
    $Node.Children = $kids
    if ($Node.Stat.Error) { return }
    $rule = $Node.Rule
    $held = $null
    try {
        $held = [NcNative]::OpenAnchor([System.IO.Path]::GetFullPath($Node.Path))
        if ($held.Problem) { $Node.Stat.Error = 'left alone: ' + $held.Problem; return }
        $entries = [object[]]@([System.IO.DirectoryInfo]::new($Node.Path).EnumerateFileSystemInfos('*', $S.ListOpts))
    }
    catch { return }
    finally { if ($held) { $held.Dispose() } }
    if ($rule.Ese) { foreach ($e in $entries) { if ($rule.Ese -contains $e.Extension) { return } } }
    $names = [string[]]@(foreach ($e in $entries) { $e.Name })
    [Array]::Sort($names, $entries, [System.StringComparer]::OrdinalIgnoreCase)
    $limit = 5000
    $walks = [System.Collections.Generic.List[object]]::new()
    $outs = [System.Collections.Generic.List[object]]::new()
    if ($rule.Recurse) {
        foreach ($e in $entries) {
            if (([int]$e.Attributes -band 16) -eq 0) { continue }
            if ($S.Guard.Deny.Contains($e.FullName)) { continue }
            if ($rule.Prune -and ($rule.Prune -contains $e.FullName)) { continue }
            if ($kids.Count -ge $limit) { $Node.Truncated = $true; break }
            $c = Add-NcDir $kids $Node ($e.Name + '\') $e.FullName $rule $Node.Anchor $Node.Floor $true 'Text'
            $c.KeepRoot = $false
            $outs.Add($c.Stat)
            $walks.Add((Get-NcWalk $c 'Scan' $null))
        }
    }
    foreach ($e in $entries) {
        if (([int]$e.Attributes -band 16) -ne 0) { continue }
        if ($rule.Keep -and ($rule.Keep -contains $e.Name)) { continue }
        if ($rule.Ext -and ($rule.Ext -notcontains $e.Extension)) { continue }
        if ($kids.Count -ge $limit) { $Node.Truncated = $true; break }
        $c = New-NcNode -Kind 'File' -Label $e.Name -Path $e.FullName -Parent $Node -Style 'Dim'
        $c.Rule = $rule; $c.Anchor = $Node.Anchor; $c.Floor = $Node.Floor; $c.KeepRoot = $false
        $stat = Get-NcFileStat $e
        $c.Stat = $stat[0]; $c.AgeDays = $stat[1]
        $kids.Add($c)
    }
    if ($walks.Count -gt 0) {
        $batches = [System.Collections.Generic.List[object]]::new()
        $size = [Math]::Max(1, [Math]::Ceiling($walks.Count / $S.Threads))
        for ($i = 0; $i -lt $walks.Count; $i += $size) { $batches.Add($walks.GetRange($i, [Math]::Min($size, $walks.Count - $i)).ToArray()) }
        [void](Start-NcWork $batches.ToArray() $outs.ToArray())
    }
}

# ============================================================================
# Part 5: numbers and selection.
# ============================================================================

function Get-NcAgeIndex($Node) {
    # which of $NcAges holds for this line: the age filter, and never below the floor
    $i = [Array]::IndexOf($NcAges, [double]$NcRules.AgeFilters[$S.Age])
    if ($Node.Floor -and $i -lt 1) { $i = 1 }
    return $i
}

function Get-NcSum($Node) {
    # files, bytes, still counting
    if ($Node.Kind -eq 'Group') {
        $f = 0L; $b = 0L; $busy = $false
        foreach ($c in $Node.Children) { $r = Get-NcSum $c; $f += $r[0]; $b += $r[1]; if ($r[2]) { $busy = $true } }
        return @($f, $b, $busy)
    }
    $i = Get-NcAgeIndex $Node
    $o = $Node.Stat
    return @([long]$o.N[$i], [long]$o.B[$i], ($o.State -ne 'done'))
}

function Get-NcSelected {
    $f = 0L; $b = 0L; $busy = $false
    foreach ($n in $S.Sel.Values) { $r = Get-NcSum $n; $f += $r[0]; $b += $r[1]; if ($r[2]) { $busy = $true } }
    return @($f, $b, $busy)
}

function Get-NcSelectedAbove($Node) {
    $p = $Node
    while ($p) { if ($S.Sel.ContainsKey($p.Id)) { return $p }; $p = $p.Parent }
    return $null
}

function Update-NcPartial {
    $S.Partial = @{}
    foreach ($n in $S.Sel.Values) { $p = $n.Parent; while ($p) { $S.Partial[$p.Id] = $true; $p = $p.Parent } }
}

function Switch-NcSelect($Node) {
    $holder = Get-NcSelectedAbove $Node
    if ($holder) {
        if ($holder.Id -eq $Node.Id) { $S.Sel.Remove($Node.Id) }
        else {
            # one line taken out of a selected parent: the parent's other lines stay selected
            $steps = @()
            $p = $Node
            while ($p.Id -ne $holder.Id) { $steps = @($p) + $steps; $p = $p.Parent }
            foreach ($step in $steps) {
                if ($step.Parent.Truncated) { Set-NcMsg 'too many entries here to take one out; deselect the folder above instead' 'Err'; return }
            }
            $S.Sel.Remove($holder.Id)
            foreach ($step in $steps) { foreach ($c in $step.Parent.Children) { if ($c.Id -ne $step.Id) { $S.Sel[$c.Id] = $c } } }
        }
    } else {
        # the line covers whatever was selected below it
        foreach ($k in @($S.Sel.Keys)) {
            $p = $S.Sel[$k].Parent
            while ($p) { if ($p.Id -eq $Node.Id) { $S.Sel.Remove($k); break }; $p = $p.Parent }
        }
        $S.Sel[$Node.Id] = $Node
    }
    Update-NcPartial
}

# ============================================================================
# Part 6: the screen.
# ============================================================================

$G = @{
    Sel = [string][char]0x25A0; Part = [string][char]0x25A1; Dot = [string][char]0x25CF; Sep = [string][char]0x203A
    Ell = [string][char]0x2026; Rule = [string][char]0x2500; Up = [string][char]0x2191; Down = [string][char]0x2193
    Right = [string][char]0x2192; Left = [string][char]0x2190; Esc = [string][char]27
}

function Get-NcStyles {
    # wjk-classic, as in dotfiles-public; plain ANSI without truecolour; NO_COLOR means no colour at all
    $mode = 'true'
    if ($env:NO_COLOR) { $mode = 'none' }
    elseif ($env:COLORTERM -match 'truecolor|24bit' -or $env:WT_SESSION) { $mode = 'true' }
    elseif ($env:SSH_CONNECTION -or $env:SSH_CLIENT -or [Environment]::OSVersion.Version.Build -lt 15063) { $mode = 'ansi' }
    switch ($mode) {
        'true' {
            return @{ Sys = '1;38;2;113;213;213'; User = '1;38;2;216;216;216'; Gold = '38;2;230;196;90'; Dim = '38;2;192;192;192'
                Sel = '38;2;128;201;154'; Err = '38;2;205;124;112'; Text = '38;2;216;216;216'; Hint = '2;38;2;192;192;192' }
        }
        'ansi' {
            return @{ Sys = '1;36'; User = '1;37'; Gold = '33'; Dim = '37'; Sel = '32'; Err = '31'; Text = ''; Hint = '2' }
        }
    }
    return @{ Sys = '1'; User = '1'; Gold = ''; Dim = ''; Sel = ''; Err = '1'; Text = ''; Hint = '2' }
}

function Format-NcSize([long]$Bytes) {
    if ($Bytes -lt 1024) { return ('{0} B' -f $Bytes) }
    if ($Bytes -lt 1MB) { return ($Bytes / 1KB).ToString('N0', $S.Inv) + ' KB' }
    if ($Bytes -lt 1GB) { return ($Bytes / 1MB).ToString('N1', $S.Inv) + ' MB' }
    if ($Bytes -lt 1TB) { return ($Bytes / 1GB).ToString('N2', $S.Inv) + ' GB' }
    return ($Bytes / 1TB).ToString('N2', $S.Inv) + ' TB'
}

function Format-NcCount([long]$Number) { $Number.ToString('N0', $S.Inv) }

function Format-NcMany([long]$Number, [string]$Word) {
    # 1 file, 2 files
    if ($Number -eq 1) { return '1 ' + $Word }
    return (Format-NcCount $Number) + ' ' + $Word + 's'
}

function Format-NcAge([double]$Days) {
    if ($Days -lt 1) { return ('{0}h' -f [int][Math]::Floor($Days * 24)) }
    return ('{0}d' -f [int][Math]::Floor($Days))
}

function Get-NcAgeText([int]$Index) {
    switch ([int]$NcAges[$Index]) {
        0 { return 'every file' }
        1 { return 'older than a day' }
        7 { return 'older than a week' }
        30 { return 'older than a month' }
    }
    return ('older than {0} days' -f $NcAges[$Index])
}

function Get-NcFit([string]$Text, [int]$Width, [switch]$Right, [switch]$Tail) {
    if ($Width -le 0) { return '' }
    if ($Text.Length -gt $Width) {
        if ($Width -eq 1) { $Text = $G.Ell }
        elseif ($Tail) { $Text = $G.Ell + $Text.Substring($Text.Length - $Width + 1) }
        else { $Text = $Text.Substring(0, $Width - 1) + $G.Ell }
    }
    if ($Right) { return $Text.PadLeft($Width) }
    return $Text.PadRight($Width)
}

function Format-NcLine([object[]]$Segs, [string]$Bar) {
    # Segs is text, style, text, style ... ; the result is exactly as wide as the screen.
    $width = $S.W
    $sb = [System.Text.StringBuilder]::new()
    $left = $width
    for ($i = 0; $i -lt $Segs.Count -and $left -gt 0; $i += 2) {
        $t = [string]$Segs[$i]
        if ($t.Length -gt $left) { $t = $t.Substring(0, $left) }
        $left -= $t.Length
        $sgr = $S.C[[string]$Segs[$i + 1]]
        if ($Bar -or -not $sgr) { [void]$sb.Append($t) }
        else { [void]$sb.Append($G.Esc).Append('[').Append($sgr).Append('m').Append($t).Append($G.Esc).Append('[0m') }
    }
    if ($Bar) {
        $sgr = '7'
        if ($S.C[$Bar]) { $sgr = '7;' + $S.C[$Bar] }
        return $G.Esc + '[' + $sgr + 'm' + $sb.ToString().PadRight($width) + $G.Esc + '[0m'
    }
    if ($left -gt 0) { [void]$sb.Append(' ', $left) }
    return $sb.ToString()
}

function Join-NcSides([object[]]$LeftSegs, [object[]]$RightSegs) {
    # left part, right part, and the gap between them
    $l = 0; for ($i = 0; $i -lt $LeftSegs.Count; $i += 2) { $l += ([string]$LeftSegs[$i]).Length }
    $r = 0; for ($i = 0; $i -lt $RightSegs.Count; $i += 2) { $r += ([string]$RightSegs[$i]).Length }
    $gap = $S.W - $l - $r
    if ($gap -lt 1) { return Format-NcLine $LeftSegs '' }
    return Format-NcLine ($LeftSegs + @((' ' * $gap), 'Text') + $RightSegs) ''
}

function Write-NcFrame([string[]]$Lines) {
    $sb = [System.Text.StringBuilder]::new()
    $all = $S.Prev.Count -ne $Lines.Count
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($all -or $S.Prev[$i] -cne $Lines[$i]) { [void]$sb.Append($G.Esc).Append('[').Append($i + 1).Append(';1H').Append($Lines[$i]) }
    }
    if ($sb.Length -gt 0) { [Console]::Out.Write($sb.ToString()) }
    $S.Prev = $Lines
}

function Complete-NcFrame($Lines, [object[]]$MsgSegs, [string]$Help) {
    # fill up to the two bottom lines: message, keys
    $blank = ' ' * $S.W
    while ($Lines.Count -lt $S.H - 2) { $Lines.Add($blank) }
    while ($Lines.Count -gt $S.H - 2) { $Lines.RemoveAt($Lines.Count - 1) }
    $Lines.Add((Format-NcLine $MsgSegs ''))
    $Lines.Add((Format-NcLine @((' ' + $Help), 'Hint') ''))
    Write-NcFrame $Lines.ToArray()
}

function Test-NcResize {
    $w = [Math]::Max(20, [Console]::WindowWidth)
    $h = [Math]::Max(8, [Console]::WindowHeight)
    if ($w -eq $S.W -and $h -eq $S.H) { return $false }
    $S.W = $w; $S.H = $h; $S.Prev = @()
    [Console]::Out.Write($G.Esc + '[2J')
    return $true
}

function Set-NcMsg([string]$Text, [string]$Style = 'Hint') { $S.Msg = $Text; $S.MsgStyle = $Style }

function Get-NcStatusBar([string]$What) {
    $left = @(' nclean', 'Sys', (' ' + $NcVersion), 'Hint', ('   ' + $env:COMPUTERNAME), 'Text')
    if ($What) { $left += @(('   ' + $What), 'Dim') }
    $tot = Get-NcSelected
    if ($S.Sel.Count -eq 0) { $right = @('nothing selected', 'Hint') }
    else {
        $more = ''
        if ($tot[2]) { $more = $G.Ell }
        $right = @(('{0} selected  {1} in {2}{3}' -f $G.Sel, (Format-NcSize $tot[1]), (Format-NcMany $tot[0] 'file'), $more), 'Sel')
    }
    $filter = [Array]::IndexOf($NcAges, [double]$NcRules.AgeFilters[$S.Age])
    $style = 'Gold'
    if ($S.Age -eq 0) { $style = 'Dim' }
    $right += @(('    age: ' + (Get-NcAgeText $filter) + ' '), $style)
    return Join-NcSides $left $right
}

function Get-NcCrumbs {
    $names = @(foreach ($lvl in $S.Path) { $lvl.Node.Label.TrimEnd('\') })
    return ($names -join (' ' + $G.Sep + ' '))
}

function Show-NcMain([bool]$Busy) {
    $lvl = $S.Path[$S.Path.Count - 1]
    $items = $lvl.Node.Children
    $body = [Math]::Max(1, $S.H - 6)
    $lvl.Cursor = [Math]::Max(0, [Math]::Min($lvl.Cursor, $items.Count - 1))
    if ($lvl.Cursor -lt $lvl.Top) { $lvl.Top = $lvl.Cursor }
    elseif ($lvl.Cursor -ge $lvl.Top + $body) { $lvl.Top = $lvl.Cursor - $body + 1 }

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add((Get-NcStatusBar ''))
    $crumb = @((' ' + (Get-NcCrumbs)), 'Text')
    if ($lvl.Node.Path) { $crumb += @(('   ' + $lvl.Node.Path), 'Dim') }
    $state = @('', 'Text')
    if ($Busy) { $state = @(('counting' + $G.Ell + ' '), 'Gold') }
    $lines.Add((Join-NcSides $crumb $state))
    $lines.Add((Format-NcLine @(($G.Rule * $S.W), 'Hint') ''))

    $nameW = [Math]::Max(16, [Math]::Min(44, $S.W - 2 - 28 - 22))
    $restW = $S.W - 2 - $nameW - 28 - 2
    $lines.Add((Format-NcLine @(('  ' + (Get-NcFit 'name' $nameW) + (Get-NcFit 'files' 11 -Right) + (Get-NcFit 'size' 12 -Right) + '     ' + '  where'), 'Hint') ''))

    for ($row = $lvl.Top; $row -lt [Math]::Min($items.Count, $lvl.Top + $body); $row++) {
        $n = $items[$row]
        $sum = Get-NcSum $n
        $selected = $null -ne (Get-NcSelectedAbove $n)
        $mark = '  '
        if ($selected) { $mark = $G.Sel + ' ' } elseif ($S.Partial[$n.Id]) { $mark = $G.Part + ' ' }
        $style = $n.Style
        $numStyle = 'Dim'
        if ($selected) { $style = 'Sel'; $numStyle = 'Sel' }
        elseif ($sum[0] -eq 0 -and -not $sum[2]) { $style = 'Hint'; $numStyle = 'Hint' }   # nothing to take: step back
        $more = ''
        if ($sum[2]) { $more = $G.Ell }
        $tag = ''
        if ($n.Mark) { $tag = '  ' + $G.Dot + ' ' + $n.Mark }
        $name = Get-NcFit $n.Label ([Math]::Max(4, $nameW - $tag.Length))
        $files = Get-NcFit ((Format-NcCount $sum[0]) + $more) 11 -Right
        $size = Get-NcFit ((Format-NcSize $sum[1]) + $more) 12 -Right
        $floor = '     '
        if ($n.Floor -and $NcAges[(Get-NcAgeIndex $n)] -eq $NcRules.FloorDays) { $floor = Get-NcFit ('>{0}d' -f $NcRules.FloorDays) 5 -Right }
        $where = ''; $whereStyle = 'Dim'
        if ($n.Stat -and $n.Stat.Error) { $where = $n.Stat.Error; $whereStyle = 'Err' }
        elseif ($n.Kind -eq 'File') { $where = (Format-NcAge $n.AgeDays) + ' old' }
        elseif ($n.Kind -eq 'Group' -and -not $n.Path) { $where = Format-NcMany $n.Children.Count 'folder' }
        elseif ($n.Path -and $n.Path -ne $n.Label -and $n.Parent.Kind -eq 'Group') { $where = $n.Path }
        if ($where.Length -gt $restW -and $whereStyle -eq 'Dim') { $where = Get-NcFit $where $restW -Tail }
        $segs = @($mark, 'Sel', $name, $style, (Get-NcFit $tag ($nameW - $name.Length)), 'Gold', $files, $numStyle, $size, $numStyle, $floor, 'Hint', '  ', 'Text', $where, $whereStyle)
        if ($row -eq $lvl.Cursor) { $lines.Add((Format-NcLine $segs $style)) } else { $lines.Add((Format-NcLine $segs '')) }
    }
    if ($items.Count -eq 0) { $lines.Add((Format-NcLine @('  nothing here', 'Hint') '')) }

    $msg = @((' ' + $S.Msg), $S.MsgStyle)
    if (-not $S.Msg) {
        if ($lvl.Node.Truncated) { $msg = @(' the first 5,000 entries are shown; v lists every file', 'Hint') }
        elseif ($S.Notes.Count -gt 0 -and $S.Path.Count -eq 1) { $msg = @((' ' + $S.Notes[0]), 'Err') }
    }
    $back = 'back'
    if ($S.Path.Count -eq 1) { $back = 'quit' }
    $help = '{0}{1} move   {2} open   {3} back   Space select   v files   a age   p purge   r rescan   Esc {4}' -f $G.Up, $G.Down, $G.Right, $G.Left, $back
    Complete-NcFrame $lines $msg $help
}

function Show-NcPager([string]$What, $Report, [string]$Kind, $Job) {
    # a scrolling list: the files of a line (Kind files) or what a purge left behind (Kind skipped)
    $top = 0
    $S.Prev = @()
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $dirty = $true
    while ($true) {
        if (Test-NcResize) { $dirty = $true }
        [void](Update-NcJobs)
        $running = $Job -and ($Job.State -eq 'Running' -or $Job.State -eq 'NotStarted')
        if ($dirty -or ($running -and $clock.ElapsedMilliseconds -ge 200) -or ($S.PagerRan -and -not $running)) {
            $S.PagerRan = $running
            $source = $Report.Lines
            if ($Kind -eq 'skipped') { $source = $Report.SkipList }
            $count = $source.Count
            $body = [Math]::Max(1, $S.H - 6)
            $top = [Math]::Max(0, [Math]::Min($top, $count - $body))
            $lines = [System.Collections.Generic.List[string]]::new()
            $lines.Add((Get-NcStatusBar ''))
            $more = ''
            if ($running) { $more = $G.Ell }
            if ($Kind -eq 'files') {
                $lines.Add((Format-NcLine @((' ' + $What), 'Text', ('   {0} in {1}{2}' -f (Format-NcSize $Report.Size), (Format-NcMany $Report.Files 'file'), $more), 'Dim') ''))
            } else {
                $lines.Add((Format-NcLine @((' ' + $What), 'Sel') ''))
            }
            $lines.Add((Format-NcLine @(($G.Rule * $S.W), 'Hint') ''))
            if ($Kind -eq 'files') { $lines.Add((Format-NcLine @(((Get-NcFit 'size' 12 -Right) + (Get-NcFit 'age' 7 -Right) + '  file'), 'Hint') '')) }
            else {
                $head = '  nothing was skipped'
                if ($count -gt 0) { $head = '  skipped, and still there:' }
                $lines.Add((Format-NcLine @($head, 'Hint') ''))
            }
            for ($i = $top; $i -lt [Math]::Min($count, $top + $body); $i++) {
                $l = $source[$i]
                if ($Kind -eq 'files') {
                    $lines.Add((Format-NcLine @((Get-NcFit (Format-NcSize $l[0]) 12 -Right), 'Dim', (Get-NcFit (Format-NcAge $l[1]) 7 -Right), 'Dim', '  ', 'Text', (Get-NcFit ([string]$l[2]) ($S.W - 21) -Tail), 'Text') ''))
                } else {
                    $lines.Add((Format-NcLine @(('  ' + (Get-NcFit ([string]$l) ($S.W - 2) -Tail)), 'Err') ''))
                }
            }
            $msg = @('', 'Hint')
            if ($Kind -eq 'files') {
                if ($count -eq 0 -and -not $running) { $msg = @(' no files here that a purge would take', 'Hint') }
                elseif ($Report.Files -gt $count) { $msg = @((' the first {0} files are listed' -f (Format-NcCount $count)), 'Hint') }
                elseif ($count -gt 0) { $msg = @((' {0} - {1} of {2}' -f ($top + 1), [Math]::Min($count, $top + $body), (Format-NcCount $count)), 'Hint') }
            }
            Complete-NcFrame $lines $msg ('{0}{1} PgUp PgDn scroll   Esc back' -f $G.Up, $G.Down)
            $clock.Restart()
            $dirty = $false
        }
        if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 25; continue }
        $k = [Console]::ReadKey($true)
        $dirty = $true
        $page = [Math]::Max(1, $S.H - 6)
        switch ($k.Key) {
            'UpArrow' { $top-- }
            'DownArrow' { $top++ }
            'PageUp' { $top -= $page }
            'PageDown' { $top += $page }
            'Home' { $top = 0 }
            'End' { $top = [int]::MaxValue - $page }
            { $_ -in 'Escape', 'LeftArrow', 'Enter' } { $S.Prev = @(); return }
            default {
                if ($k.KeyChar -in 'q', 'v') { $S.Prev = @(); return }
                if ($k.KeyChar -eq 'k') { $top-- } elseif ($k.KeyChar -eq 'j') { $top++ }
            }
        }
        if ($top -lt 0) { $top = 0 }
    }
}

function Show-NcFiles($Node) {
    # v: every file of the line that a purge would take, under the age filter in force
    $report = New-NcReport
    $leaves = [System.Collections.Generic.List[object]]::new()
    Get-NcLeaves $Node $leaves
    $walks = @(foreach ($n in $leaves) { Get-NcWalk $n 'List' $report })
    $ctl = @{ Cancel = $false }
    foreach ($w in $walks) { $w.Ctl = $ctl }
    $job = Start-NcWork @(, $walks) @($report)
    $what = (Get-NcCrumbs)
    if ($Node.Id -ne $S.Path[$S.Path.Count - 1].Node.Id) { $what = $what + ' ' + $G.Sep + ' ' + $Node.Label.TrimEnd('\') }
    Show-NcPager $what $report 'files' $job
    $ctl.Cancel = $true
}

function Open-NcNode($Node) {
    if ($Node.Kind -eq 'File') { return }
    if ($Node.Kind -eq 'Dir') {
        if (-not $Node.Browse) { Show-NcFiles $Node; return }
        if ($null -eq $Node.Children) { Read-NcChildren $Node }
    }
    if ($Node.Children.Count -eq 0) {
        if ($Node.Stat -and $Node.Stat.Error) { Set-NcMsg $Node.Stat.Error 'Err' } else { Set-NcMsg 'nothing in there' }
        return
    }
    $S.Path.Add(@{ Node = $Node; Cursor = 0; Top = 0 })
}

function Invoke-NcPurge {
    # p: one confirmation with the total, then the purge, then what was skipped
    if ($S.Sel.Count -eq 0) { Set-NcMsg 'nothing selected: Space selects the line under the cursor'; return }
    if ($S.NoPurge) { Set-NcMsg ('purging is not possible here: ' + $S.NoPurge) 'Err'; return }
    [void](Update-NcLoggedOn)        # the totals below already keep a newcomer's young files
    $tot = Get-NcSelected
    if ($tot[2]) { Set-NcMsg ('still counting' + $G.Ell + ' one moment') 'Gold'; return }
    if ($tot[0] -eq 0) { Set-NcMsg 'nothing to purge in the selection'; return }
    $chosen = @($S.Sel.Values | Sort-Object { $_.Id })

    # --- the confirmation: what goes, how much, and one question ---
    $S.Prev = @()
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add((Get-NcStatusBar ''))
    $lines.Add((Format-NcLine @(' what a purge takes', 'Text') ''))
    $lines.Add((Format-NcLine @(($G.Rule * $S.W), 'Hint') ''))
    $room = [Math]::Max(1, $S.H - 10)
    $shown = 0
    foreach ($n in $chosen) {
        if ($shown -ge $room - 1 -and $chosen.Count -gt $room) { $lines.Add((Format-NcLine @(('  and ' + (Format-NcMany ($chosen.Count - $shown) 'more line')), 'Hint') '')); break }
        $sum = Get-NcSum $n
        $name = $n.Label
        $p = $n.Parent
        while ($p -and $p.Parent) { $name = $p.Label.TrimEnd('\') + ' ' + $G.Sep + ' ' + $name; $p = $p.Parent }
        $lines.Add((Format-NcLine @(('  ' + (Get-NcFit $name ([Math]::Max(16, $S.W - 50)))), 'Sel', (Get-NcFit (Format-NcCount $sum[0]) 11 -Right), 'Dim',
                    (Get-NcFit (Format-NcSize $sum[1]) 12 -Right), 'Dim', ('   ' + (Get-NcAgeText (Get-NcAgeIndex $n))), 'Hint') ''))
        $shown++
    }
    $lines.Add((' ' * $S.W))
    $lines.Add((Format-NcLine @(('  Purge {0} in {1}?' -f (Format-NcSize $tot[1]), (Format-NcMany $tot[0] 'file')), 'Err') ''))
    $lines.Add((Format-NcLine @('  This is permanent: nothing goes to the recycle bin. Files in use are skipped and counted.', 'Hint') ''))
    Complete-NcFrame $lines @('', 'Hint') 'y purge   any other key: back'
    # Only a key pressed after the question is on the screen answers it.
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }
    while (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 25; if (Test-NcResize) { $S.Prev = @(); return } }
    $k = [Console]::ReadKey($true)
    $S.Prev = @()
    if ($k.KeyChar -ne 'y' -and $k.KeyChar -ne 'Y') { Set-NcMsg 'nothing purged'; return }
    [void](Update-NcLoggedOn)        # once more, right before the purge

    # --- the purge ---
    $run = Start-NcPurge $chosen
    if ($run.Error) { Set-NcMsg $run.Error 'Err'; return }
    $parts = $run.Parts; $job = $run.Job; $ctl = $run.Ctl
    $report = @{ Files = 0L; Size = 0L; Skipped = 0L; SkippedSize = 0L; Dirs = 0L; Guarded = 0L }
    $stopped = $false
    while ($job.State -eq 'Running' -or $job.State -eq 'NotStarted') {
        [void](Test-NcResize)
        $report = Get-NcTotals $parts
        $lines = [System.Collections.Generic.List[string]]::new()
        $lines.Add((Get-NcStatusBar ''))
        $lines.Add((Format-NcLine @((' purging' + $G.Ell), 'Gold') ''))
        $lines.Add((Format-NcLine @(($G.Rule * $S.W), 'Hint') ''))
        $lines.Add((Format-NcLine @(('  purged   {0} in {1}' -f (Format-NcSize $report.Size), (Format-NcMany $report.Files 'file')), 'Sel') ''))
        $lines.Add((Format-NcLine @(('  skipped  {0}' -f (Format-NcMany $report.Skipped 'file')), 'Err') ''))
        $note = @('', 'Hint')
        if ($stopped) { $note = @((' stopping' + $G.Ell), 'Gold') }
        Complete-NcFrame $lines $note 'Esc stop'
        if ([Console]::KeyAvailable) {
            if ([Console]::ReadKey($true).Key -eq 'Escape') { $ctl.Cancel = $true; $stopped = $true }
        } else { Start-Sleep -Milliseconds 80 }
    }
    [void](Update-NcJobs)
    $report = Get-NcTotals $parts
    $S.Sel = @{}; $S.Partial = @{}
    $what = 'purged {0} in {1}' -f (Format-NcSize $report.Size), (Format-NcMany $report.Files 'file')
    if ($report.Dirs -gt 0) { $what += ', {0}' -f (Format-NcMany $report.Dirs 'empty folder') }
    $what += '   skipped {0} ({1})' -f (Format-NcMany $report.Skipped 'file'), (Format-NcSize $report.SkippedSize)
    if ($report.Guarded -gt 0) { $what += '   {0} with database files left alone' -f (Format-NcMany $report.Guarded 'folder') }
    if ($stopped) { $what += '   stopped early' }
    $logged = Write-NcLogPurge $parts $report $stopped
    Show-NcPager $what $report 'skipped' $null
    Reset-NcTree
    if ($logged) { Set-NcMsg $logged 'Err' } else { Set-NcMsg $what 'Sel' }
}

function Start-NcPurge($Chosen) {
    # The purge itself, without the screen: one report per chosen line, so the
    # log can say what each line gave. Runs in the background; returns the parts,
    # the job and the switch that stops it.
    if ($S.NoPurge) { return @{ Error = 'purging is not possible here: ' + $S.NoPurge } }
    $ctl = @{ Cancel = $false }
    $parts = @(foreach ($n in $Chosen) { @{ Node = $n; Report = (New-NcReport ([bool]$S.LogFile)); Age = (Get-NcAgeText (Get-NcAgeIndex $n)) } })
    $walks = [System.Collections.Generic.List[object]]::new()
    foreach ($part in $parts) {
        $leaves = [System.Collections.Generic.List[object]]::new()
        Get-NcLeaves $part.Node $leaves
        foreach ($leaf in $leaves) { $w = Get-NcWalk $leaf 'Purge' $part.Report; $w.Ctl = $ctl; $walks.Add($w) }
    }
    if ($S.LogFile) {
        $filter = Get-NcAgeText ([Array]::IndexOf($NcAges, [double]$NcRules.AgeFilters[$S.Age]))
        try { Write-NcLogPlan $parts $walks $filter }
        catch {
            $S.NoPurge = 'the confirmed plan could not be written to the log (' + $_.Exception.Message + ')'
            return @{ Error = 'nothing purged: ' + $S.NoPurge }
        }
    }
    $S.Ctl.Cancel = $true        # the counting stops: its numbers are about to be wrong
    $job = Start-NcWork @(, $walks.ToArray()) @($parts | ForEach-Object { $_.Report })
    return @{ Parts = $parts; Job = $job; Ctl = $ctl }
}

function Get-NcTotals($Parts) {
    # the reports of all chosen lines added up, skipped files from all of them
    $t = @{ Files = 0L; Size = 0L; Skipped = 0L; SkippedSize = 0L; Dirs = 0L; Guarded = 0L
        SkipList = [System.Collections.ArrayList]::new() }
    foreach ($part in $Parts) {
        $r = $part.Report
        foreach ($k in 'Files', 'Size', 'Skipped', 'SkippedSize', 'Dirs', 'Guarded') { $t[$k] += [long]$r[$k] }
        $t.SkipList.AddRange(@($r.SkipList.ToArray()))
    }
    return $t
}

# ============================================================================
# The log (-Log): one Markdown file per run, in the folder nclean was started
# from. A purge is not possible when the log cannot be written.
# ============================================================================

function Write-NcLogText([string]$Text) {
    $S.LogWriter.Write($Text)
    $S.LogWriter.Flush()
    $S.LogWriter.BaseStream.Flush($true)
}

function Open-NcLog {
    if (-not $NcLogDir) { return }
    $stream = $null
    try {
        $stamp = (Get-Date).ToString('yyyy-MM-dd-HHmm', $S.Inv)
        for ($i = 1; -not $stream; $i++) {
            $name = 'nclean-{0}-log.md' -f $stamp
            if ($i -gt 1) { $name = 'nclean-{0}-{1}-log.md' -f $stamp, $i }
            $path = [System.IO.Path]::Combine($NcLogDir, $name)
            try {
                $stream = [System.IO.FileStream]::new($path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
            } catch [System.IO.IOException] {
                if (($_.Exception.GetBaseException().HResult -band 0xffff) -notin 80, 183) { throw }
            }
        }
        $S.LogWriter = [System.IO.StreamWriter]::new($stream, [System.Text.UTF8Encoding]::new($false))
        $text = [System.Text.StringBuilder]::new()
        [void]$text.AppendLine('# nclean log').AppendLine()
        [void]$text.AppendLine('- Machine: ' + $env:COMPUTERNAME)
        [void]$text.AppendLine('- User: ' + [Security.Principal.WindowsIdentity]::GetCurrent().Name)
        [void]$text.AppendLine('- Version: nclean ' + $NcVersion)
        [void]$text.AppendLine('- Started: ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz', $S.Inv))
        [void]$text.AppendLine('- Age filter at start: ' + (Get-NcAgeText ([Array]::IndexOf($NcAges, [double]$NcRules.AgeFilters[$S.Age]))))
        Write-NcLogText $text.ToString()
        $S.LogFile = $path
        $S.LogPurges = 0
        Set-NcMsg ('log: ' + $path)
    } catch {
        if ($stream) { $stream.Dispose() }
        $S.LogWriter = $null
        $S.NoPurge = 'the log cannot be written in ' + $NcLogDir + ' (' + $_.Exception.Message + ')'
        Set-NcMsg ('purging is not possible here: ' + $S.NoPurge) 'Err'
    }
}

function Get-NcLineName($Node) {
    $name = $Node.Label.TrimEnd('\')
    $p = $Node.Parent
    while ($p -and $p.Parent) { $name = $p.Label.TrimEnd('\') + ' > ' + $name; $p = $p.Parent }
    return $name
}

function Write-NcLogPlan($Parts, $Walks, [string]$Filter) {
    $t = [System.Text.StringBuilder]::new()
    [void]$t.AppendLine().AppendLine(('## Purge {0}, {1}' -f ($S.LogPurges + 1), (Get-Date).ToString('HH:mm:ss', $S.Inv))).AppendLine()
    [void]$t.AppendLine('Age filter: ' + $Filter).AppendLine()
    [void]$t.AppendLine('### Confirmed plan').AppendLine()
    foreach ($part in $Parts) {
        $sum = Get-NcSum $part.Node
        [void]$t.AppendLine(('- {0}: {1} in {2}' -f (Get-NcLineName $part.Node), (Format-NcSize $sum[1]), (Format-NcMany $sum[0] 'file')))
    }
    [void]$t.AppendLine().AppendLine('```text')
    foreach ($w in $Walks) { [void]$t.AppendLine(('{0}  {1}' -f (Get-NcAgeText ([Array]::IndexOf($NcAges, $w.MinAgeDays))), $w.Path)) }
    [void]$t.AppendLine('```')
    Write-NcLogText $t.ToString()
    $S.LogPurges++
}

function Write-NcLogPurge($Parts, $Total, [bool]$Stopped) {
    # returns a message when the log could not be written, otherwise nothing
    if (-not $S.LogFile) { return $null }
    $cell = { param($t) ([string]$t).Replace('|', '\|') }
    $t = [System.Text.StringBuilder]::new()
    [void]$t.AppendLine().AppendLine('### Result').AppendLine()
    [void]$t.AppendLine('| Line | Age rule | Purged | Size | Empty folders | Skipped |')
    [void]$t.AppendLine('| --- | --- | --- | ---: | ---: | ---: |')
    foreach ($part in $Parts) {
        $r = $part.Report
        [void]$t.AppendLine(('| {0} | {1} | {2} | {3} | {4} | {5} |' -f (& $cell (Get-NcLineName $part.Node)), $part.Age,
                (Format-NcMany $r.Files 'file'), (Format-NcSize $r.Size), (Format-NcCount $r.Dirs), (Format-NcCount $r.Skipped)))
    }
    [void]$t.AppendLine()
    [void]$t.AppendLine(('Total: purged {0} in {1}, {2}; skipped {3} ({4}).' -f (Format-NcSize $Total.Size), (Format-NcMany $Total.Files 'file'),
            (Format-NcMany $Total.Dirs 'empty folder'), (Format-NcMany $Total.Skipped 'file'), (Format-NcSize $Total.SkippedSize)))
    if ($Total.Guarded -gt 0) { [void]$t.AppendLine(('{0} with database files left alone.' -f (Format-NcMany $Total.Guarded 'folder'))) }
    if ($Stopped) { [void]$t.AppendLine('Stopped early with Esc.') }
    [void]$t.AppendLine().AppendLine(('### Skipped ({0})' -f (Format-NcCount $Total.SkipList.Count))).AppendLine()
    if ($Total.SkipList.Count -eq 0) { [void]$t.AppendLine('Nothing was skipped.') }
    else {
        [void]$t.AppendLine('```text')
        foreach ($line in $Total.SkipList) { [void]$t.AppendLine([string]$line) }
        [void]$t.AppendLine('```')
        if ($Total.Skipped -gt $Total.SkipList.Count) { [void]$t.AppendLine(('The first {0} are listed.' -f (Format-NcCount $Total.SkipList.Count))) }
    }
    $count = 0
    foreach ($part in $Parts) { $count += $part.Report.PurgedList.Count }
    [void]$t.AppendLine().AppendLine(('### Purged files ({0})' -f (Format-NcCount $count))).AppendLine()
    if ($count -eq 0) { [void]$t.AppendLine('No file was purged.') }
    else {
        [void]$t.AppendLine('```text')
        foreach ($part in $Parts) {
            foreach ($f in $part.Report.PurgedList) { [void]$t.AppendLine((Get-NcFit (Format-NcSize $f[0]) 10 -Right) + '  ' + [string]$f[1]) }
        }
        [void]$t.AppendLine('```')
    }
    try {
        Write-NcLogText $t.ToString()
        return $null
    } catch {
        $S.NoPurge = 'the log cannot be written (' + $_.Exception.Message + ')'
        return 'the purge happened, but the log could not be written: ' + $_.Exception.Message
    }
}

function Close-NcLog {
    if (-not $S.LogFile) { return }
    $t = [System.Text.StringBuilder]::new().AppendLine()
    if ($S.LogPurges -eq 0) { [void]$t.AppendLine('Nothing was purged.') }
    [void]$t.AppendLine('Ended: ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz', $S.Inv))
    try { Write-NcLogText $t.ToString() } catch { }
    finally {
        try { $S.LogWriter.Dispose() } catch { }
        $S.LogWriter = $null
    }
}

function Reset-NcTree {
    # count again, and come back to the same place
    $keys = @(foreach ($lvl in $S.Path) { $lvl.Node.Label + '|' + $lvl.Node.Path })
    $spots = @(foreach ($lvl in $S.Path) { $lvl.Cursor })
    if ($S.Ctl) { $S.Ctl.Cancel = $true }
    Build-NcTree
    $S.Path[0].Cursor = $spots[0]
    for ($i = 1; $i -lt $keys.Count; $i++) {
        $here = $S.Path[$S.Path.Count - 1].Node
        $next = $null
        foreach ($c in $here.Children) { if (($c.Label + '|' + $c.Path) -eq $keys[$i]) { $next = $c; break } }
        if (-not $next -or $next.Kind -eq 'File') { break }
        if ($next.Kind -eq 'Dir') { if (-not $next.Browse) { break }; Read-NcChildren $next }
        if ($next.Children.Count -eq 0) { break }
        $S.Path.Add(@{ Node = $next; Cursor = $spots[$i]; Top = 0 })
    }
}

function Invoke-NcKey($Key) {
    $lvl = $S.Path[$S.Path.Count - 1]
    $items = $lvl.Node.Children
    $current = $null
    if ($items.Count -gt 0) { $current = $items[[Math]::Max(0, [Math]::Min($lvl.Cursor, $items.Count - 1))] }
    $page = [Math]::Max(1, $S.H - 6)
    $S.Msg = ''
    if ($Key.Key -eq 'C' -and ($Key.Modifiers -band [ConsoleModifiers]::Control)) { $S.Quit = $true; return }
    switch ($Key.Key) {
        'UpArrow' { $lvl.Cursor--; return }
        'DownArrow' { $lvl.Cursor++; return }
        'PageUp' { $lvl.Cursor -= $page; return }
        'PageDown' { $lvl.Cursor += $page; return }
        'Home' { $lvl.Cursor = 0; return }
        'End' { $lvl.Cursor = $items.Count - 1; return }
        { $_ -in 'RightArrow', 'Enter' } { if ($current) { Open-NcNode $current }; return }
        'LeftArrow' { if ($S.Path.Count -gt 1) { $S.Path.RemoveAt($S.Path.Count - 1) }; return }
        'Escape' { if ($S.Path.Count -gt 1) { $S.Path.RemoveAt($S.Path.Count - 1) } else { $S.Quit = $true }; return }
        'Spacebar' { if ($current) { Switch-NcSelect $current }; return }
    }
    switch -CaseSensitive ([string]$Key.KeyChar) {
        'q' { $S.Quit = $true }
        'k' { $lvl.Cursor-- }
        'j' { $lvl.Cursor++ }
        'v' { if ($current) { Show-NcFiles $current } }
        'a' { $S.Age = ($S.Age + 1) % $NcRules.AgeFilters.Count }
        'p' { Invoke-NcPurge }
        'r' { Reset-NcTree; Set-NcMsg 'counting again' }
    }
}

function Start-NcScreen {
    $S.C = Get-NcStyles
    $before = @{ Encoding = [Console]::OutputEncoding; CtrlC = [Console]::TreatControlCAsInput; Title = $Host.UI.RawUI.WindowTitle }
    $problem = $null
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        [Console]::TreatControlCAsInput = $true
        $Host.UI.RawUI.WindowTitle = 'nclean'
        # the other screen, no cursor, no line wrap
        [Console]::Out.Write($G.Esc + '[?1049h' + $G.Esc + '[?25l' + $G.Esc + '[?7l')
        [void](Test-NcResize)
        Write-NcFrame @((Format-NcLine @(' nclean', 'Sys', ('   looking around' + $G.Ell), 'Hint') ''))
        try { Initialize-NcNative } catch { $S.NoPurge = $_.Exception.Message }
        Open-NcLog
        Build-NcTree
        $dirty = $true
        $wasBusy = $true
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not $S.Quit) {
            if (Test-NcResize) { $dirty = $true }
            $busy = Update-NcJobs
            if ($dirty -or $busy -ne $wasBusy -or ($busy -and $clock.ElapsedMilliseconds -ge 150)) {
                Show-NcMain $busy
                $clock.Restart(); $dirty = $false; $wasBusy = $busy
            }
            if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 25; continue }
            $n = 0
            while ([Console]::KeyAvailable -and $n -lt 30 -and -not $S.Quit) { Invoke-NcKey ([Console]::ReadKey($true)); $n++ }
            $dirty = $true
        }
    }
    catch { $problem = $_ }
    finally {
        if ($S.Ctl) { $S.Ctl.Cancel = $true }
        Close-NcLog
        [Console]::Out.Write($G.Esc + '[0m' + $G.Esc + '[?7h' + $G.Esc + '[?25h' + $G.Esc + '[?1049l')
        [Console]::TreatControlCAsInput = $before.CtrlC
        [Console]::OutputEncoding = $before.Encoding
        $Host.UI.RawUI.WindowTitle = $before.Title
        foreach ($j in $S.Jobs) { Remove-Job -Job $j.Job -Force -ErrorAction SilentlyContinue }
    }
    if ($S.LogFile) { Write-Host ('nclean log: ' + $S.LogFile) }
    if ($problem) {
        Write-Host ('nclean stopped: ' + $problem.Exception.Message)
        Write-Host $problem.ScriptStackTrace
        if ($Elevated) { [void](Read-Host 'Enter closes this window') }
        exit 1
    }
}

function Show-NcPlain {
    # the overview as text, for a console that cannot do full screen; nothing is purged
    Initialize-NcNative
    Build-NcTree
    while (Update-NcJobs) { Start-Sleep -Milliseconds 100 }
    Write-Output ('nclean {0} on {1}: what a purge would take. Nothing is purged in this listing.' -f $NcVersion, $env:COMPUTERNAME)
    foreach ($note in $S.Notes) { Write-Output $note }
    Write-Output ''
    foreach ($line in $S.Root.Children) {
        $sum = Get-NcSum $line
        $tag = ''
        if ($line.Mark) { $tag = '  (' + $line.Mark + ')' }
        if ($line.Stat -and $line.Stat.Error) { $tag += '  ' + $line.Stat.Error }
        $rule = ''
        if ($line.Floor) { $rule = '  ' + (Get-NcAgeText (Get-NcAgeIndex $line)) }
        Write-Output ('{0,-44} {1,11} {2,12}{3}' -f ($line.Label + $tag), (Format-NcCount $sum[0]), (Format-NcSize $sum[1]), $rule)
        if ($line.Kind -ne 'Group') { continue }
        foreach ($c in $line.Children) {
            $sum = Get-NcSum $c
            $where = $c.Path
            if ($c.Stat -and $c.Stat.Error) { $where = $c.Stat.Error }
            elseif ($c.Kind -eq 'Group') { $where = Format-NcMany $c.Children.Count 'folder' }
            Write-Output ('  {0,-42} {1,11} {2,12}  {3}' -f $c.Label, (Format-NcCount $sum[0]), (Format-NcSize $sum[1]), $where)
        }
    }
    foreach ($j in $S.Jobs) { Remove-Job -Job $j.Job -Force -ErrorAction SilentlyContinue }
}

if ($NcPlain) { Show-NcPlain } else { Start-NcScreen }
