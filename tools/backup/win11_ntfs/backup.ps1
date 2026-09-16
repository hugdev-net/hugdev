[CmdletBinding()]
param(
    [ValidateSet('backup', 'verify')]
    [string]$Operation = 'backup',

    [string]$ConfigPath = (Join-Path $PSScriptRoot 'backup.config.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not ('BackupCancellation' -as [type])) {
    Add-Type -TypeDefinition @'
using System;

public static class BackupCancellation
{
    public static volatile bool Requested;

    public static void Install()
    {
        Console.CancelKeyPress += delegate(object sender, ConsoleCancelEventArgs e) {
            e.Cancel = true;
            Requested = true;
        };
    }
}
'@
}

[BackupCancellation]::Requested = $false
[BackupCancellation]::Install()

function Test-Cancelled {
    if ([BackupCancellation]::Requested) {
        throw [System.OperationCanceledException]::new('Operation cancelled by user.')
    }
}

function Get-FullPathWithSeparator {
    param([Parameter(Mandatory)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path)
    if (-not $full.EndsWith([System.IO.Path]::DirectorySeparatorChar)) {
        $full += [System.IO.Path]::DirectorySeparatorChar
    }
    return $full
}

function Assert-RelativePath {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or
        [System.IO.Path]::IsPathRooted($Path) -or
        ($Path -split '[\\/]') -contains '..') {
        throw "$Name must be a non-empty relative path without '..': $Path"
    }
}

function Get-BackupConfig {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Config file not found: $Path (copy and edit backup.config.example.json first)"
    }

    $config = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $config.target -or -not $config.sources -or $config.sources.Count -eq 0) {
        throw 'Config must contain target and at least one sources entry.'
    }
    if ([string]::IsNullOrWhiteSpace([string]$config.target.volumeLabel) -or
        [string]::IsNullOrWhiteSpace([string]$config.target.driveId)) {
        throw 'target.volumeLabel and target.driveId must not be empty.'
    }
    Assert-RelativePath -Path ([string]$config.target.backupRoot) -Name 'target.backupRoot'

    $destinations = @{}
    foreach ($source in $config.sources) {
        if ([string]::IsNullOrWhiteSpace([string]$source.path)) {
            throw 'source.path must not be empty.'
        }
        Assert-RelativePath -Path ([string]$source.destination) -Name 'source.destination'
        $key = ([string]$source.destination).TrimEnd('\', '/').ToLowerInvariant()
        if ($destinations.ContainsKey($key)) {
            throw "Duplicate source destination: $($source.destination)"
        }
        $destinations[$key] = $true
    }
    return $config
}

function Find-TargetDrive {
    param([Parameter(Mandatory)]$Target)

    $matches = @()
    foreach ($drive in [System.IO.DriveInfo]::GetDrives()) {
        if (-not $drive.IsReady -or $drive.DriveFormat -ne 'NTFS' -or
            $drive.VolumeLabel -ne [string]$Target.volumeLabel) {
            continue
        }

        $marker = Join-Path $drive.RootDirectory.FullName '.backup-drive-id'
        if ((Test-Path -LiteralPath $marker -PathType Leaf) -and
            ((Get-Content -LiteralPath $marker -Raw -Encoding UTF8).Trim() -eq ([string]$Target.driveId).Trim())) {
            $matches += $drive.RootDirectory.FullName
        }
    }

    if ($matches.Count -eq 0) {
        throw 'No NTFS drive matches both the configured volume label and .backup-drive-id.'
    }
    if ($matches.Count -gt 1) {
        throw "Multiple target drives matched; refusing to continue: $($matches -join ', ')"
    }
    return $matches[0]
}

function Get-SourceItems {
    param(
        [Parameter(Mandatory)][System.IO.DirectoryInfo]$Root,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Errors
    )

    $directories = [System.Collections.Generic.List[System.IO.DirectoryInfo]]::new()
    $files = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    $pending = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $pending.Push($Root)

    while ($pending.Count -gt 0) {
        Test-Cancelled
        $directory = $pending.Pop()
        $directories.Add($directory)
        try {
            foreach ($item in $directory.EnumerateFileSystemInfos()) {
                Test-Cancelled
                if ($item -is [System.IO.DirectoryInfo]) {
                    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                        Write-Warning "Skipped reparse-point directory: $($item.FullName)"
                    } else {
                        $pending.Push($item)
                    }
                } elseif ($item -is [System.IO.FileInfo]) {
                    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                        Write-Warning "Skipped reparse-point file: $($item.FullName)"
                    } else {
                        $files.Add($item)
                    }
                }
            }
        } catch {
            $Errors.Add("Cannot enumerate directory $($directory.FullName): $($_.Exception.Message)")
        }
    }

    return [pscustomobject]@{ Directories = $directories; Files = $files }
}

function Get-RelativePath {
    param(
        [Parameter(Mandatory)][string]$RootWithSeparator,
        [Parameter(Mandatory)][string]$FullPath
    )

    if (-not $FullPath.StartsWith($RootWithSeparator, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside the source root: $FullPath"
    }
    return $FullPath.Substring($RootWithSeparator.Length)
}

function Test-FileMatches {
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$Source,
        [Parameter(Mandatory)][string]$Destination
    )

    if (-not [System.IO.File]::Exists($Destination)) {
        return $false
    }
    $target = [System.IO.FileInfo]::new($Destination)
    return $Source.Length -eq $target.Length -and
        $Source.LastWriteTimeUtc.Ticks -eq $target.LastWriteTimeUtc.Ticks
}

function Copy-ToTemporaryFile {
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$Source,
        [Parameter(Mandatory)][string]$TemporaryPath
    )

    $beforeLength = $Source.Length
    $beforeTime = $Source.LastWriteTimeUtc
    [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($TemporaryPath)) | Out-Null

    $input = $null
    $output = $null
    try {
        $input = [System.IO.File]::Open($Source.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
        $output = [System.IO.File]::Open($TemporaryPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $buffer = [byte[]]::new(1MB)
        while (($read = $input.Read($buffer, 0, $buffer.Length)) -gt 0) {
            Test-Cancelled
            $output.Write($buffer, 0, $read)
        }
        $output.Flush($true)
    } finally {
        if ($output) { $output.Dispose() }
        if ($input) { $input.Dispose() }
    }

    $Source.Refresh()
    if (-not $Source.Exists -or $Source.Length -ne $beforeLength -or
        $Source.LastWriteTimeUtc.Ticks -ne $beforeTime.Ticks) {
        throw "Source changed while being copied: $($Source.FullName)"
    }

    [System.IO.File]::SetLastWriteTimeUtc($TemporaryPath, $beforeTime)
    $temporary = [System.IO.FileInfo]::new($TemporaryPath)
    if ($temporary.Length -ne $beforeLength -or $temporary.LastWriteTimeUtc.Ticks -ne $beforeTime.Ticks) {
        throw "Temporary file verification failed: $($Source.FullName)"
    }
}

function Commit-TemporaryFile {
    param(
        [Parameter(Mandatory)][string]$TemporaryPath,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][System.IO.FileAttributes]$Attributes
    )

    $parent = [System.IO.Path]::GetDirectoryName($Destination)
    [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    if ([System.IO.File]::Exists($Destination)) {
        $oldAttributes = [System.IO.File]::GetAttributes($Destination)
        try {
            if (($oldAttributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                [System.IO.File]::SetAttributes($Destination, $oldAttributes -band (-bnot [System.IO.FileAttributes]::ReadOnly))
            }
            $replacedFile = $TemporaryPath + '.replaced'
            [System.IO.File]::Replace($TemporaryPath, $Destination, $replacedFile)
            [System.IO.File]::SetAttributes($replacedFile, [System.IO.FileAttributes]::Normal)
            [System.IO.File]::Delete($replacedFile)
        } catch {
            if ([System.IO.File]::Exists($Destination)) {
                [System.IO.File]::SetAttributes($Destination, $oldAttributes)
            }
            throw
        }
    } else {
        [System.IO.File]::Move($TemporaryPath, $Destination)
    }
    [System.IO.File]::SetAttributes($Destination, $Attributes)
}

function Clear-StaleStagingSessions {
    param([Parameter(Mandatory)][string]$StagingRoot)

    if (-not [System.IO.Directory]::Exists($StagingRoot)) { return }
    $cutoff = [DateTime]::UtcNow.AddHours(-24)
    foreach ($directory in [System.IO.DirectoryInfo]::new($StagingRoot).EnumerateDirectories()) {
        Test-Cancelled
        if ($directory.CreationTimeUtc -ge $cutoff) { continue }
        $owner = Join-Path $directory.FullName '.staging-owner'
        if ([System.IO.File]::Exists($owner) -and
            [System.IO.File]::ReadAllText($owner).Trim() -eq 'win11-ntfs-backup') {
            Remove-StagingSession -SessionPath $directory.FullName -StagingRoot $StagingRoot
            Write-Host "Removed stale staging session: $($directory.Name)"
        } else {
            Write-Warning "Ignored unknown directory in staging area: $($directory.FullName)"
        }
    }
}

function Remove-StagingSession {
    param(
        [Parameter(Mandatory)][string]$SessionPath,
        [Parameter(Mandatory)][string]$StagingRoot
    )

    if (-not [System.IO.Directory]::Exists($SessionPath)) { return }
    $sessionFull = Get-FullPathWithSeparator $SessionPath
    $stagingFull = Get-FullPathWithSeparator $StagingRoot
    $owner = Join-Path $SessionPath '.staging-owner'
    if (-not $sessionFull.StartsWith($stagingFull, [System.StringComparison]::OrdinalIgnoreCase) -or
        -not [System.IO.File]::Exists($owner) -or
        ([System.IO.File]::ReadAllText($owner).Trim() -ne 'win11-ntfs-backup')) {
        Write-Warning "Staging directory failed the safety check and was not removed: $SessionPath"
        return
    }
    Remove-Item -LiteralPath $SessionPath -Recurse -Force
}

function Invoke-Verify {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$DataRoot
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    $checked = 0
    foreach ($mapping in $Config.sources) {
        Test-Cancelled
        $sourceRoot = [System.IO.DirectoryInfo]::new([System.IO.Path]::GetFullPath([string]$mapping.path))
        if (-not $sourceRoot.Exists) {
            $errors.Add("Source directory does not exist: $($sourceRoot.FullName)")
            continue
        }
        $sourcePrefix = Get-FullPathWithSeparator $sourceRoot.FullName
        $destinationRoot = Join-Path $DataRoot ([string]$mapping.destination)
        $items = Get-SourceItems -Root $sourceRoot -Errors $errors
        foreach ($file in $items.Files) {
            Test-Cancelled
            $relative = Get-RelativePath -RootWithSeparator $sourcePrefix -FullPath $file.FullName
            $destination = Join-Path $destinationRoot $relative
            $checked++
            if (-not (Test-FileMatches -Source $file -Destination $destination)) {
                $errors.Add("Missing or different: $($file.FullName) -> $destination")
            }
        }
    }

    Write-Host "Verification complete: checked $checked file(s), found $($errors.Count) issue(s)."
    foreach ($message in $errors) { Write-Warning $message }
    return $errors.Count -eq 0
}

function Invoke-Backup {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$DataRoot,
        [Parameter(Mandatory)][string]$StagingRoot
    )

    Clear-StaleStagingSessions -StagingRoot $StagingRoot
    $sessionId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N'))
    $sessionPath = Join-Path $StagingRoot $sessionId
    [System.IO.Directory]::CreateDirectory($sessionPath) | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $sessionPath '.staging-owner'), 'win11-ntfs-backup', [System.Text.UTF8Encoding]::new($false))

    $errors = [System.Collections.Generic.List[string]]::new()
    $copied = 0
    $skipped = 0
    try {
        foreach ($mapping in $Config.sources) {
            Test-Cancelled
            $sourceRoot = [System.IO.DirectoryInfo]::new([System.IO.Path]::GetFullPath([string]$mapping.path))
            if (-not $sourceRoot.Exists) {
                $errors.Add("Source directory does not exist: $($sourceRoot.FullName)")
                continue
            }
            $sourcePrefix = Get-FullPathWithSeparator $sourceRoot.FullName
            $destinationRoot = Join-Path $DataRoot ([string]$mapping.destination)
            $temporaryRoot = Join-Path $sessionPath ([string]$mapping.destination)
            $items = Get-SourceItems -Root $sourceRoot -Errors $errors

            foreach ($directory in $items.Directories) {
                $relative = if ($directory.FullName -eq $sourceRoot.FullName) { '' } else {
                    Get-RelativePath -RootWithSeparator $sourcePrefix -FullPath $directory.FullName
                }
                [System.IO.Directory]::CreateDirectory((Join-Path $destinationRoot $relative)) | Out-Null
            }

            foreach ($file in $items.Files) {
                Test-Cancelled
                $relative = Get-RelativePath -RootWithSeparator $sourcePrefix -FullPath $file.FullName
                $destination = Join-Path $destinationRoot $relative
                if (Test-FileMatches -Source $file -Destination $destination) {
                    $skipped++
                    continue
                }

                $temporary = (Join-Path $temporaryRoot $relative) + '.partial'
                try {
                    Copy-ToTemporaryFile -Source $file -TemporaryPath $temporary
                    Commit-TemporaryFile -TemporaryPath $temporary -Destination $destination -Attributes $file.Attributes
                    $copied++
                    Write-Host "Backed up: $($file.FullName)"
                } catch [System.OperationCanceledException] {
                    throw
                } catch {
                    $errors.Add("Backup failed $($file.FullName): $($_.Exception.Message)")
                }
            }
        }
    } finally {
        Remove-StagingSession -SessionPath $sessionPath -StagingRoot $StagingRoot
    }

    Write-Host "Copy phase complete: copied $copied, skipped $skipped, failed $($errors.Count)."
    foreach ($message in $errors) { Write-Warning $message }
    if ($errors.Count -gt 0) { return $false }

    if ($null -eq $Config.verifyAfterBackup -or [bool]$Config.verifyAfterBackup) {
        return Invoke-Verify -Config $Config -DataRoot $DataRoot
    }
    return $true
}

$exitCode = 1
try {
    $config = Get-BackupConfig -Path $ConfigPath
    $driveRoot = Find-TargetDrive -Target $config.target
    $backupRoot = Join-Path $driveRoot ([string]$config.target.backupRoot)
    $dataRoot = Join-Path $backupRoot 'data'
    $stagingRoot = Join-Path $backupRoot '.staging'

    foreach ($mapping in $config.sources) {
        $sourceFull = Get-FullPathWithSeparator ([string]$mapping.path)
        $targetFull = Get-FullPathWithSeparator $backupRoot
        if ($sourceFull.StartsWith($targetFull, [System.StringComparison]::OrdinalIgnoreCase) -or
            $targetFull.StartsWith($sourceFull, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Source and backup directories must not contain each other: $($mapping.path)"
        }
    }

    Write-Host "Target drive: $driveRoot (label: $($config.target.volumeLabel))"
    if ($Operation -eq 'verify') {
        $success = Invoke-Verify -Config $config -DataRoot $dataRoot
    } else {
        [System.IO.Directory]::CreateDirectory($dataRoot) | Out-Null
        [System.IO.Directory]::CreateDirectory($stagingRoot) | Out-Null
        $success = Invoke-Backup -Config $config -DataRoot $dataRoot -StagingRoot $stagingRoot
    }
    $exitCode = if ($success) { 0 } else { 3 }
} catch [System.OperationCanceledException] {
    Write-Warning 'Operation cancelled. Committed files remain valid; unfinished staging files were removed.'
    $exitCode = 2
} catch {
    Write-Error $_.Exception.Message
    $exitCode = 1
}

exit $exitCode
