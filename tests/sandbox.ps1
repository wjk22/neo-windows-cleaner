#Requires -Version 7.0
# Run in an elevated PowerShell on Maverick. All purge targets are fixtures.
$ErrorActionPreference = 'Stop'
if ($env:COMPUTERNAME -ne 'MAVERICK') { throw 'Run this sandbox on Maverick.' }

function Read-Script([string]$Path) {
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }
    return $ast.EndBlock.Statements
}

# Load definitions without starting the console, scanning the machine or installing anything.
$repo = Split-Path -Parent $PSScriptRoot
$definitions = @(Read-Script (Join-Path $repo 'nclean.ps1') | Where-Object {
    $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -or
    $_.Extent.Text -match '^\$(NcVersion|NcRules|NcAges|NcNativeSource|S|G)([ .]|$)'
})
. ([scriptblock]::Create(($definitions.Extent.Text -join [Environment]::NewLine)))
Initialize-NcNative

$script:Passed = 0
function Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:Passed++
    Write-Output ('PASS ' + $Message)
}

function New-Fixture([string]$Relative) {
    $folder = Join-Path $sandbox $Relative
    [void][System.IO.Directory]::CreateDirectory($folder)
    return $folder
}

function New-TestFile([string]$Path, [int]$Days = 4) {
    [System.IO.File]::WriteAllText($Path, 'fixture')
    $stamp = [DateTime]::UtcNow.AddDays(-$Days)
    [System.IO.File]::SetCreationTimeUtc($Path, $stamp)
    [System.IO.File]::SetLastWriteTimeUtc($Path, $stamp)
}

function Run-Walk([string]$Path, [string]$Anchor, [hashtable]$Rule, [string]$Mode = 'Purge',
    [double]$Age = 1, [bool]$Single = $false, [bool]$KeepRoot = $true, [datetime]$CountedAt = [DateTime]::UtcNow) {
    $out = if ($Mode -eq 'Scan') { New-NcOut } else { New-NcReport $true }
    Invoke-NcWalk -Path $Path -Anchor $Anchor -Rule $Rule -Mode $Mode -Out $out -Ages $NcAges -MinAgeDays $Age `
        -IsFile $Single -KeepRoot $KeepRoot -Guard $S.Guard -Ctl @{ Cancel = $false } -CountedAt $CountedAt
    if ($out.SkipList -match '^failed:') { throw ($out.SkipList -join [Environment]::NewLine) }
    return $out
}

function Test-Anchor {
    $outside = New-Fixture 'anchor-target\real\cache'
    $sentinel = Join-Path $outside 'retained.txt'
    New-TestFile $sentinel
    $link = Join-Path $sandbox 'anchor-link'
    [void](New-Item -ItemType Junction -Path $link -Target (Split-Path (Split-Path $outside -Parent) -Parent))
    try {
        $scan = Run-Walk (Join-Path $link 'real\cache') (Join-Path $link 'real') $NcRules.Kinds.All 'Scan'
        Check ($scan.Error -like "*link at or above its anchor*$link*") 'scan skips a junction above the anchor and names it'
        $run = Run-Walk (Join-Path $link 'real\cache') $link $NcRules.Kinds.All
        Check ($run.Skipped -eq 1 -and $run.SkipList[0] -like "*link at or above its anchor*$link*") 'purge skips a junction at the anchor and names it'
        $run = Run-Walk $link $sandbox $NcRules.Kinds.All
        Check ($run.Skipped -eq 1 -and $run.SkipList[0] -like "*not where its path says*$link*") 'purge still names a linked line below a real anchor'
        Check (@(Resolve-NcPaths ($link + '\*')).Count -eq 0) 'wildcard expansion refuses a linked parent'
        Check (Test-Path -LiteralPath $sentinel) 'the file beyond the junction stays'
    } finally { (Get-Item -LiteralPath $link).Delete() }
}

function Test-SharingAndAge {
    $target = New-Fixture 'sharing'
    $held = Join-Path $target 'writing.txt'
    $old = Join-Path $target 'old.txt'
    $young = Join-Path $target 'young.txt'
    New-TestFile $held
    New-TestFile $old
    New-TestFile $young 0
    $handle = [System.IO.File]::Open($held, 'Open', 'Write', 'ReadWrite, Delete')
    try {
        $run = Run-Walk $target $sandbox $NcRules.Kinds.All
        Check ($run.Files -eq 1 -and -not (Test-Path -LiteralPath $old)) 'purge takes the eligible closed file'
        Check ($run.Skipped -eq 1 -and $run.SkipList[0] -like "in use: *writing.txt") 'an open writer is in use even with purge sharing'
        Check ((Test-Path -LiteralPath $held) -and (Test-Path -LiteralPath $young)) 'the open and young files stay'
    } finally { $handle.Dispose() }
    $run = Run-Walk $target $sandbox $NcRules.Kinds.All
    Check ($run.Files -eq 1 -and -not (Test-Path -LiteralPath $held)) 'the eligible file goes after the writer closes'
    $changed = Join-Path $target 'changed.txt'
    New-TestFile $changed 10
    [System.IO.File]::SetLastWriteTimeUtc($changed, [DateTime]::UtcNow.AddDays(-4))
    $run = Run-Walk $target $sandbox $NcRules.Kinds.All -CountedAt ([DateTime]::UtcNow.AddDays(-6))
    Check ($run.Skipped -eq 1 -and $run.SkipList[0] -like 'written to since it was counted: *changed.txt') 'a closed file written to since the count also stays'
}

function Test-Exchange {
    $diagnostics = New-Fixture 'exchange\Logging\diagnostics'
    $database = New-Fixture 'exchange\Logging\diagnostics\database-logs'
    $inDatabase = Join-Path $database 'database.log'
    $diagnostic = Join-Path $diagnostics 'diagnostic.log'
    New-TestFile $inDatabase
    New-TestFile $diagnostic
    $logAttribute = $NcRules.Exchange.DbLog.ToLowerInvariant()
    $edbAttribute = $NcRules.Exchange.DbFile.ToLowerInvariant()
    $alias = Join-Path $sandbox 'exchange-alias'
    [void](New-Item -ItemType Junction -Path $alias -Target $diagnostics)
    try {
        $good = @{ Properties = @{ $logAttribute = (Join-Path $alias '.\database-logs\') } }
        $edbOnly = @{ Properties = @{ $edbAttribute = (Join-Path $diagnostics 'mailbox.edb') } }
        $relative = @{ Properties = @{ $logAttribute = 'relative\transaction-logs' } }
        Check (-not (Get-NcDbExclusions @()).Known) 'Exchange rejects an empty LDAP result'
        Check (-not (Get-NcDbExclusions @($good, $edbOnly)).Known) 'Exchange rejects a partial LDAP result even with an EDB path'
        Check (-not (Get-NcDbExclusions @($relative)).Known) 'Exchange rejects a relative log path'
        $known = Get-NcDbExclusions @($good)
        Check ($known.Known -and $known.Databases[0] -eq (Join-Path $alias 'database-logs')) 'Exchange accepts and normalizes a full log path without an EDB path'
        $S.Guard.PhysicalExclude.Add([NcNative]::ExcludedDirectory($known.Databases[0])) | Out-Null
        $run = Run-Walk $diagnostics $sandbox $NcRules.Kinds.ExLog
        Check ($run.Files -eq 1 -and (Test-Path -LiteralPath $inDatabase)) 'the canonical Exchange exclusion protects a database reached by another path'
        $run = Run-Walk $inDatabase $sandbox $NcRules.Kinds.ExLog Purge 1 $true
        Check ($run.Skipped -eq 1 -and $run.SkipList[0] -like '*a mail database*') 'the same Exchange exclusion protects a directly selected file'
    } finally {
        $S.Guard.PhysicalExclude.Clear()
        (Get-Item -LiteralPath $alias).Delete()
    }
}

function Test-Logging {
    $time = Get-Date
    function Get-Date { $time }
    $script:NcLogDir = New-Fixture 'log'
    $stamp = (Get-Date).ToString('yyyy-MM-dd-HHmm', $S.Inv)
    $original = Join-Path $NcLogDir ('nclean-{0}-log.md' -f $stamp)
    [System.IO.File]::WriteAllText($original, 'keep this log')
    Open-NcLog
    Check ($S.LogFile -and $S.LogFile -ne $original -and [System.IO.File]::ReadAllText($original) -eq 'keep this log') 'logging uses a new name and preserves an existing log'
    $opened = $false
    try {
        $other = [System.IO.File]::OpenWrite($S.LogFile)
        $opened = $true
        $other.Dispose()
    } catch [System.IO.IOException] { }
    Check (-not $opened) 'the log stays open and excludes a second writer'

    $target = New-Fixture 'logged-purge'
    $file = Join-Path $target 'planned.txt'
    New-TestFile $file
    $nodes = [System.Collections.Generic.List[object]]::new()
    $node = Add-NcDir $nodes $null 'Test line' $target $NcRules.Kinds.All $sandbox $false $true 'Text'
    $node.Stat = Run-Walk $target $sandbox $NcRules.Kinds.All Scan
    $run = Start-NcPurge @($node)
    Check (-not $run.Error -and $run.Job) 'logged purge starts after the plan is flushed'
    $plan = Get-Content -LiteralPath $S.LogFile -Raw
    Check ($plan.Contains('### Confirmed plan') -and $plan.Contains($target) -and $plan.Contains('Test line')) 'confirmed plan records the line and the full path'
    $run.Job | Wait-Job | Out-Null
    if ($run.Job.State -ne 'Completed') { throw 'The purge job did not complete.' }
    [void](Update-NcJobs)
    $totals = Get-NcTotals $run.Parts
    Check ($totals.Files -eq 1 -and -not (Test-Path -LiteralPath $file)) 'logged purge completed inside the sandbox'
    $problem = Write-NcLogPurge $run.Parts $totals $false
    $report = Get-Content -LiteralPath $S.LogFile -Raw
    Check (-not $problem -and $report.IndexOf('### Confirmed plan') -lt $report.IndexOf('### Result') -and $report.Contains($file)) 'the result follows the plan and lists the purged file'

    $next = Join-Path $target 'must-stay.txt'
    New-TestFile $next
    $S.LogWriter.Dispose()
    $run = & { $ErrorActionPreference = 'Continue'; Start-NcPurge @($node) }
    Check ($run.Error -like '*confirmed plan could not be written*' -and -not $run.Job) 'a plan write failure prevents the purge job from starting'
    Check (Test-Path -LiteralPath $next) 'the file stays after the plan write fails'
    Close-NcLog

    $S.NoPurge = $null
    $S.LogFile = $null
    $script:NcLogDir = $original
    Open-NcLog
    $run = Start-NcPurge @($node)
    Check ($run.Error -like '*log cannot be written*' -and -not $run.Job) 'an unavailable log directory also prevents a purge'
}

function Test-PublishedRules {
    $target = New-Fixture 'tmp-search'
    $pruned = New-Fixture 'tmp-search\pruned'
    $prunedFile = Join-Path $pruned 'kept.tmp'
    $accepted = Join-Path $target 'eligible.tmp'
    $otherExt = Join-Path $target 'kept.log'
    $readonly = Join-Path $target 'readonly.tmp'
    foreach ($file in @($prunedFile, $accepted, $otherExt, $readonly)) { New-TestFile $file }
    [System.IO.File]::SetAttributes($readonly, [System.IO.FileAttributes]::ReadOnly)
    $rule = $NcRules.Kinds.Tmp.Clone()
    $rule.Prune = @($pruned)
    $scan = Run-Walk $target $sandbox $rule Scan
    $list = Run-Walk $target $sandbox $rule List
    $purge = Run-Walk $target $sandbox $rule
    Check ($scan.N[1] -eq 2 -and $list.Files -eq 2 -and $purge.Files -eq 2) 'scan, list and purge agree on the pruned and extension-filtered temp walk'
    Check ((Test-Path -LiteralPath $prunedFile) -and (Test-Path -LiteralPath $otherExt)) 'pruned and other-extension files stay'
    Check (-not (Test-Path -LiteralPath $readonly)) 'eligible read-only files are purged'

    $privateFolder = New-Fixture 'protected'
    $privateFile = Join-Path $privateFolder 'kept.txt'
    New-TestFile $privateFile
    $S.Guard.Inside = @($privateFolder)
    $run = Run-Walk $privateFile $sandbox $NcRules.Kinds.All Purge 1 $true
    Check ($run.Skipped -eq 1 -and (Test-Path -LiteralPath $privateFile)) 'a directly selected file in protected data stays'
    $S.Guard.Inside = @()

    $longFolder = $sandbox
    for ($i = 0; $i -lt 4; $i++) { $longFolder = Join-Path $longFolder (('long{0}-' -f $i) + ('x' * 80)) }
    [void][System.IO.Directory]::CreateDirectory($longFolder)
    $longFile = Join-Path $longFolder 'long.txt'
    New-TestFile $longFile
    $run = Run-Walk $longFile $longFolder $NcRules.Kinds.All Purge 1 $true
    Check ($longFile.Length -gt 260 -and $run.Files -eq 1) 'the anchor and purge handles support a long path'

    $ese = New-Fixture 'ese-marker'
    $eseLog = Join-Path $ese 'transaction.log'
    New-TestFile $eseLog
    New-TestFile (Join-Path $ese 'database.chk')
    $run = Run-Walk $ese $sandbox $NcRules.Kinds.ExLog
    Check ($run.Guarded -eq 1 -and (Test-Path -LiteralPath $eseLog)) 'an ESE marker protects the whole Exchange folder'

    $bin = New-Fixture 'recycle'
    $metadata = Join-Path $bin '$I123456'
    $contents = Join-Path $bin '$R123456'
    $youngMetadata = Join-Path $bin '$I234567'
    $youngContents = Join-Path $bin '$R234567'
    foreach ($file in @($metadata, $contents, $youngContents)) { New-TestFile $file 10 }
    New-TestFile $youngMetadata 0
    New-TestFile (Join-Path $bin 'desktop.ini') 10
    $lock = [System.IO.File]::Open($contents, 'Open', 'Read', 'Read')
    try {
        $run = Run-Walk $bin $sandbox $NcRules.Kinds.Recycle Purge 7
        Check ($run.Files -eq 0 -and (Test-Path -LiteralPath $metadata)) 'recycle metadata stays with an in-use payload'
    } finally { $lock.Dispose() }
    $run = Run-Walk $bin $sandbox $NcRules.Kinds.Recycle Purge 7
    Check ($run.Files -eq 2 -and -not (Test-Path -LiteralPath $metadata)) 'the eligible recycle pair is purged together'
    Check ((Test-Path -LiteralPath $youngContents) -and (Test-Path -LiteralPath (Join-Path $bin 'desktop.ini'))) 'recycle age comes from metadata and desktop.ini stays'
}

function Test-MsiStaging {
    $test = {
        param([string]$InstallPath)
        $ErrorActionPreference = 'Stop'
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($InstallPath, [ref]$tokens, [ref]$errors)
        if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }
        $f = $ast.EndBlock.Statements | Where-Object {
            $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $_.Name -in 'New-PwshStagingDirectory', 'Install-Pwsh'
        }
        . ([scriptblock]::Create(($f.Extent.Text -join [Environment]::NewLine)))

        function Assert-StagingAcl([string]$Path) {
            $acl = Get-Acl -LiteralPath $Path
            $ids = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]).IdentityReference.Value | Sort-Object -Unique)
            if ($ids.Count -ne 2 -or 'S-1-5-18' -notin $ids -or 'S-1-5-32-544' -notin $ids) {
                throw ('Unexpected identities on MSI staging path ' + $Path)
            }
        }

        function Get-Command([string]$Name, $ErrorAction) {
            if ($Name -ne 'winget.exe') { Microsoft.PowerShell.Core\Get-Command $Name -ErrorAction $ErrorAction }
        }
        function Say([string]$Text) { }
        function Find-Pwsh { return $true }

        $script:stagedMsi = $null
        $script:signatureChecked = $false
        $script:installerCalled = $false
        $ReleaseList = 'https://example.invalid/metadata.json'
        $Downloads = 'https://example.invalid/releases'
        function Invoke-WebRequest([switch]$UseBasicParsing, $Uri, $OutFile) {
            if (-not $OutFile) { return @{ Content = '{"LTSReleaseTag":["v7.6.10"]}' } }
            $folder = Split-Path -Parent $OutFile
            $root = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
            if ((Split-Path -Parent $folder) -ne $root -or -not (Get-Acl -LiteralPath $folder).AreAccessRulesProtected) {
                throw 'The download folder must be ACL-protected under Program Files.'
            }
            Assert-StagingAcl $folder
            [System.IO.File]::WriteAllText($OutFile, 'MSI test fixture')
            Assert-StagingAcl $OutFile
            $script:stagedMsi = $OutFile
        }
        function Get-AuthenticodeSignature([string]$FilePath) {
            if ($FilePath -ne $script:stagedMsi) { throw 'The signature must be checked on the staged MSI.' }
            $script:signatureChecked = $true
            $status = if ($script:validSignature) { 'Valid' } else { 'HashMismatch' }
            return @{ Status = $status; SignerCertificate = @{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, C=US' } }
        }
        function Start-Process([string]$FilePath, [string[]]$ArgumentList, [switch]$Wait, [switch]$PassThru) {
            if (-not $script:signatureChecked -or $FilePath -ne (Join-Path ([Environment]::SystemDirectory) 'msiexec.exe') -or
                $ArgumentList[1] -ne ('"' + $script:stagedMsi + '"')) { throw 'Only the verified staged MSI may be handed to Windows Installer.' }
            Assert-StagingAcl $script:stagedMsi
            $script:installerCalled = $true
            return @{ ExitCode = 0 }
        }

        $script:validSignature = $true
        Install-Pwsh
        if (-not $script:installerCalled -or (Test-Path -LiteralPath (Split-Path -Parent $script:stagedMsi))) {
            throw 'The valid MSI did not reach Windows Installer or its staging folder remains.'
        }
        $script:validSignature = $false
        $script:installerCalled = $false
        $rejected = $false
        try { Install-Pwsh } catch {
            if ($_.Exception.Message -notlike '*HashMismatch*') { throw }
            $rejected = $true
        }
        if (-not $rejected -or $script:installerCalled -or (Test-Path -LiteralPath (Split-Path -Parent $script:stagedMsi))) {
            throw 'The invalid MSI was not refused and cleaned up.'
        }
    }
    $installPath = Join-Path $repo 'install.ps1'
    & $test $installPath
    Check $true 'PowerShell 7 stages the MSI under the protected ACL, checks the signature and rejects a mismatch'
    $command = $test.ToString().Replace('param([string]$InstallPath)', ('$InstallPath = ' + "'" + $installPath.Replace("'", "''") + "'"))
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
    & (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe') -NoProfile -NonInteractive -EncodedCommand $encoded
    Check ($LASTEXITCODE -eq 0) 'Windows PowerShell 5.1 follows the same protected MSI flow'
}

$sandbox = Join-Path $env:ProgramData ('nclean-sandbox-' + [Guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($sandbox)
$S.Guard = @{
    Above = @(); Inside = @(); Exclude = @()
    Deny = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    PhysicalExclude = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
}
$S.Ctl = @{ Cancel = $false }
try {
    Test-Anchor
    Test-SharingAndAge
    Test-Exchange
    Test-PublishedRules
    Test-Logging
    Test-MsiStaging
    Write-Output ('{0} checks passed on {1}.' -f $script:Passed, $env:COMPUTERNAME)
} finally {
    Close-NcLog
    Remove-Item -LiteralPath $sandbox -Recurse -Force
}
