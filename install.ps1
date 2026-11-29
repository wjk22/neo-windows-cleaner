<#
.SYNOPSIS
  Installs nclean on this computer: PowerShell 7 if it is missing, nclean into
  Program Files, and the nclean command on the PATH.

.DESCRIPTION
  Runs under Windows PowerShell 5.1 and under PowerShell 7. It shows what it
  will do, asks once, and asks for administrator rights once.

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
    [string]$From       # set by install.ps1 itself for its elevated half: the folder to copy from
)

$ErrorActionPreference = 'Stop'

$Target = Join-Path $env:ProgramFiles 'nclean'       # nclean.ps1, README.md, LICENSE, VERSION
$Bin = Join-Path $Target 'bin'                       # nclean.cmd; this folder goes on the PATH
$Files = @('nclean.ps1', 'README.md', 'LICENSE', 'VERSION')
$PathKey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

function Find-Pwsh {
    $found = Get-Command pwsh.exe -ErrorAction SilentlyContinue
    if ($found) { return $found.Source }
    $usual = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
    if (Test-Path -LiteralPath $usual) { return $usual }
    return $null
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
    # The elevated half runs from a local copy: an elevated console does not see
    # the mapped drives of the console that started it.
    $stage = Join-Path $env:TEMP ('nclean-install-' + [Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $stage)
    try {
        Copy-Item -LiteralPath $PSCommandPath -Destination $stage
        foreach ($name in $Files) {
            $source = Join-Path $PSScriptRoot $name
            if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $stage }
        }
        $line = '-NoLogo -NoProfile -ExecutionPolicy {0} -File "{1}" -Yes -From "{2}" {3}' -f (Get-ExecutionPolicy), (Join-Path $stage 'install.ps1'), $stage, ($More -join ' ')
        try { $process = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $line -Wait -PassThru }
        catch { throw 'Administrator rights are needed, and the elevation was not granted.' }
        if ($process.ExitCode -ne 0) { throw 'The elevated part did not finish. Nothing more was changed.' }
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
        }
        if (-not $From) { Write-Host 'nclean is removed.' }
        exit 0
    }

    # --------------------------------------------------------------- install ---
    $source = $PSScriptRoot
    if ($From) { $source = $From }
    if (-not (Test-Path -LiteralPath (Join-Path $source 'nclean.ps1'))) { throw ('nclean.ps1 is not next to install.ps1 in ' + $source) }

    if (-not $From) {
        $pwsh = Find-Pwsh
        $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
        if (-not $pwsh -and -not $winget) {
            throw 'PowerShell 7 is missing and winget is not available here. Install PowerShell 7 from https://aka.ms/powershell and run install.ps1 again.'
        }
        if (-not $Yes) {
            Write-Host ''
            Write-Host 'nclean install'
            if ($pwsh) { Write-Host ('  PowerShell 7   found: {0}' -f $pwsh) }
            else { Write-Host '  PowerShell 7   will be installed: winget install Microsoft.PowerShell' }
            Write-Host ('  nclean         {0}' -f $Target)
            Write-Host ('  command        nclean, by adding {0} to the PATH of this computer' -f $Bin)
            Write-Host ''
            $answer = Read-Host 'Install? [Y/n]'
            if ($answer -and $answer -notmatch '^\s*y') { Write-Host 'Nothing changed.'; exit 0 }
        }
        if (-not $pwsh) {
            & winget.exe install --id Microsoft.PowerShell --exact --source winget --accept-source-agreements --accept-package-agreements
            if (-not (Find-Pwsh)) { throw 'PowerShell 7 was not found after its installation. Nothing else was changed; run install.ps1 again.' }
        }
        if (-not $IsAdmin) {
            Invoke-Elevated @()
            Write-Host ''
            Write-Host 'nclean is installed. Open a new console and type: nclean'
            exit 0
        }
    }

    # this part runs with administrator rights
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
    if (-not $From) {
        Write-Host ''
        Write-Host 'nclean is installed. Open a new console and type: nclean'
    }
    exit 0
}
catch {
    Write-Host ('install.ps1: ' + $_.Exception.Message)
    exit 1
}
