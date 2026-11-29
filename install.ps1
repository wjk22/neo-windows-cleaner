<#
.SYNOPSIS
  Installs nclean on this computer: PowerShell 7 if it is missing, nclean into
  Program Files, and the nclean command on the PATH.

.DESCRIPTION
  Runs under Windows PowerShell 5.1 and under PowerShell 7. It shows what it
  will do, asks once, and asks for administrator rights once.

  PowerShell 7 comes from winget where winget is there, otherwise from
  Microsoft's MSI of the current long-term release (Windows Server 2019 and
  2022 have no winget). The MSI's signature is checked before it runs.

  nclean is copied to a local folder, so it starts the same way wherever the
  clone is, a mapped network drive included.

.PARAMETER Uninstall
  Removes nclean and its PATH entry again. PowerShell 7 stays.

.PARAMETER Yes
  Do not ask; install (or uninstall) right away.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File install.ps1
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$Yes,
    [string]$From,      # set by install.ps1 itself for its elevated half: the folder to copy from
    [string]$Report     # likewise: where the elevated half writes what it did
)

$ErrorActionPreference = 'Stop'

$Target = Join-Path $env:ProgramFiles 'nclean'       # nclean.ps1, README.md, LICENSE, VERSION
$Bin = Join-Path $Target 'bin'                       # nclean.cmd; this folder goes on the PATH
$Files = @('nclean.ps1', 'README.md', 'LICENSE', 'VERSION')
$PathKey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
# Microsoft's list of PowerShell releases; the MSI comes from the long-term release named there.
$ReleaseList = 'https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json'
$Downloads = 'https://github.com/PowerShell/PowerShell/releases/download'

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

function Say([string]$Text) {
    # The elevated half runs in a window of its own that closes at the end, so
    # it also writes what it says into a file the first half shows afterwards.
    Write-Host $Text
    if ($Report) { Add-Content -LiteralPath $Report -Value $Text -Encoding UTF8 }
}

function Find-Pwsh {
    $found = Get-Command pwsh.exe -ErrorAction SilentlyContinue
    if ($found) { return $found.Source }
    $usual = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
    if (Test-Path -LiteralPath $usual) { return $usual }
    return $null
}

function New-PwshStagingDirectory {
    # Start under the system's Program Files directory and set the ACL when
    # creating the folder. The downloaded package inherits this ACL.
    $programs = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
    if (-not $programs) { throw 'The system Program Files directory was not found.' }
    $path = Join-Path $programs ('nclean-pwsh-' + [Guid]::NewGuid().ToString('N'))
    $acl = [System.Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $admins = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $acl.SetOwner($admins)
    foreach ($sid in @($admins, [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    $dir = [System.IO.DirectoryInfo]::new($path)
    if ($PSVersionTable.PSEdition -eq 'Desktop') { $dir.Create($acl) }
    else { [System.IO.FileSystemAclExtensions]::Create($dir, $acl) }
    return $path
}

function Install-Pwsh {
    # with administrator rights: winget as a shortcut, Microsoft's MSI otherwise
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($winget) {
        Say 'Installing PowerShell 7 with winget ...'
        & $winget.Source install --id Microsoft.PowerShell --exact --source winget --silent --accept-source-agreements --accept-package-agreements | Out-Null
        if (Find-Pwsh) { return }
        Say 'winget did not install it; taking the MSI from Microsoft instead.'
    }
    $ProgressPreference = 'SilentlyContinue'      # in Windows PowerShell the progress bar makes downloads very slow
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $list = (Invoke-WebRequest -UseBasicParsing -Uri $ReleaseList).Content | ConvertFrom-Json
    $tag = [string](@($list.LTSReleaseTag) | Select-Object -First 1)
    if ($tag -notmatch '^v7\.\d+\.\d+$') { throw ('Microsoft''s release list names no usable long-term release (' + $tag + ').') }
    $arch = $env:PROCESSOR_ARCHITEW6432
    if (-not $arch) { $arch = $env:PROCESSOR_ARCHITECTURE }
    switch ($arch) { 'AMD64' { $arch = 'x64' } 'ARM64' { $arch = 'arm64' } 'x86' { $arch = 'x86' } default { throw ('No PowerShell MSI for this processor: ' + $arch) } }
    $name = 'PowerShell-{0}-win-{1}.msi' -f $tag.Substring(1), $arch
    $folder = New-PwshStagingDirectory
    try {
        $msi = Join-Path $folder $name
        Say ('Downloading ' + $name + ' from github.com/PowerShell ...')
        Invoke-WebRequest -UseBasicParsing -Uri ($Downloads + '/' + $tag + '/' + $name) -OutFile $msi
        $signature = Get-AuthenticodeSignature -FilePath $msi
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)') {
            throw ('The downloaded MSI is not signed by Microsoft (' + $signature.Status + '). Nothing was installed.')
        }
        Say ('Installing PowerShell ' + $tag.Substring(1) + ' ...')
        $msiexec = Join-Path ([Environment]::SystemDirectory) 'msiexec.exe'
        $process = Start-Process -FilePath $msiexec -ArgumentList @('/package', ('"' + $msi + '"'), '/quiet', '/norestart', 'ADD_PATH=1') -Wait -PassThru
        if ($process.ExitCode -ne 0 -and $process.ExitCode -ne 3010) { throw ('The PowerShell installer ended with code ' + $process.ExitCode + '.') }
    } finally {
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (-not (Find-Pwsh)) { throw 'PowerShell 7 was not found after its installation.' }
}

function Set-MachinePath([string]$Folder, [bool]$Present) {
    # Adds or removes this one folder. Everything else in PATH stays exactly as
    # it is, %NAME% parts included: the value is read and written unexpanded.
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($PathKey, $true)
    try {
        $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        if ($raw) { $kind = $key.GetValueKind('Path') }
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($part in $raw.Split(';')) {
            if ($part.TrimEnd('\') -ne $Folder.TrimEnd('\')) { $parts.Add($part) }
        }
        if ($Present) {
            if ($parts.Count -gt 0 -and $parts[$parts.Count - 1] -eq '') { $parts.Insert($parts.Count - 1, $Folder) }
            else { $parts.Add($Folder) }
        }
        $new = $parts -join ';'
        if ($new -eq $raw) { return }
        $key.SetValue('Path', $new, $kind)
    } finally { $key.Close() }

    # tell running programs (Explorer, so new consoles) that the environment changed
    if (-not ('NcInstall.Win32' -as [type])) {
        Add-Type -Namespace NcInstall -Name Win32 -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint msg, UIntPtr wParam, string lParam, uint flags, uint timeout, out UIntPtr result);
'@
    }
    $result = [UIntPtr]::Zero
    [void][NcInstall.Win32]::SendMessageTimeout([IntPtr]0xFFFF, 0x1A, [UIntPtr]::Zero, 'Environment', 2, 2000, [ref]$result)
}

function Invoke-Elevated([string[]]$More) {
    # One UAC prompt for everything. The elevated half runs from a local copy:
    # an elevated console does not see the mapped drives of the one that started it.
    $stage = Join-Path $env:TEMP ('nclean-install-' + [Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $stage)
    $said = Join-Path $stage 'report.txt'
    try {
        Copy-Item -LiteralPath $PSCommandPath -Destination $stage
        foreach ($name in $Files) {
            $source = Join-Path $PSScriptRoot $name
            if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $stage }
        }
        $line = '-NoLogo -NoProfile -ExecutionPolicy {0} -File "{1}" -Yes -From "{2}" -Report "{3}" {4}' -f (Get-ExecutionPolicy), (Join-Path $stage 'install.ps1'), $stage, $said, ($More -join ' ')
        try { $process = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $line -Wait -PassThru }
        catch { throw 'Administrator rights are needed, and the elevation was not granted.' }
        if (Test-Path -LiteralPath $said) { Get-Content -LiteralPath $said | ForEach-Object { Write-Host $_ } }
        if ($process.ExitCode -ne 0) { throw 'The part with administrator rights did not finish.' }
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
}

try {
    # ------------------------------------------------------------- uninstall ---
    if ($Uninstall) {
        if (-not $Yes) {
            Write-Host ''
            Write-Host 'nclean uninstall'
            Write-Host ('  remove   {0}' -f $Target)
            Write-Host ('  PATH     {0} is taken out again' -f $Bin)
            Write-Host ''
            $answer = Read-Host 'Uninstall? [Y/n]'
            if ($answer -and $answer -notmatch '^\s*y') { Write-Host 'Nothing changed.'; exit 0 }
        }
        if (-not $IsAdmin) { Invoke-Elevated @('-Uninstall') }
        else {
            Set-MachinePath $Bin $false
            if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Recurse -Force }
            Say 'nclean is removed.'
        }
        exit 0
    }

    # --------------------------------------------------------------- install ---
    $source = $PSScriptRoot
    if ($From) { $source = $From }
    if (-not (Test-Path -LiteralPath (Join-Path $source 'nclean.ps1'))) { throw ('nclean.ps1 is not next to install.ps1 in ' + $source) }

    if (-not $Yes) {
        $pwsh = Find-Pwsh
        Write-Host ''
        Write-Host 'nclean install'
        if ($pwsh) { Write-Host ('  PowerShell 7   found: {0}' -f $pwsh) }
        elseif (Get-Command winget.exe -ErrorAction SilentlyContinue) { Write-Host '  PowerShell 7   will be installed with winget' }
        else { Write-Host '  PowerShell 7   will be installed from Microsoft''s MSI (long-term release, signature checked)' }
        Write-Host ('  nclean         {0}' -f $Target)
        Write-Host ('  command        nclean, by adding {0} to the PATH of this computer' -f $Bin)
        Write-Host ''
        $answer = Read-Host 'Install? [Y/n]'
        if ($answer -and $answer -notmatch '^\s*y') { Write-Host 'Nothing changed.'; exit 0 }
    }
    if (-not $IsAdmin) {
        Invoke-Elevated @()
        Write-Host ''
        Write-Host 'Open a new console and type: nclean'
        exit 0
    }

    # this part runs with administrator rights
    if (-not (Find-Pwsh)) { Install-Pwsh }
    [void](New-Item -ItemType Directory -Path $Bin -Force)
    foreach ($name in $Files) {
        $file = Join-Path $source $name
        if (-not (Test-Path -LiteralPath $file)) { continue }
        Copy-Item -LiteralPath $file -Destination $Target -Force
        Unblock-File -LiteralPath (Join-Path $Target $name)
    }
    $shim = @('@echo off', 'pwsh.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\nclean.ps1" %*')
    Set-Content -LiteralPath (Join-Path $Bin 'nclean.cmd') -Value $shim -Encoding ASCII
    Set-MachinePath $Bin $true
    Say ('nclean is installed in ' + $Target + '.')
    if (-not $From) { Write-Host 'Open a new console and type: nclean' }
    exit 0
}
catch {
    Say ('install.ps1: ' + $_.Exception.Message)
    exit 1
}
