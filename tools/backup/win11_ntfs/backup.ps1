<#
Windows 11 NTFS 安全归档备份脚本

设计原则：
1. 源目录只读，脚本永远不修改或删除源文件。
2. 正式备份区只新增或覆盖，源文件删除后保留目标端旧副本。
3. 新内容先写入 .staging，验证后再通过同卷移动/替换提交。
4. 一致性检查比较内容长度、三个 UTC 时间戳和文件属性，不计算哈希。
5. 不跟随重解析点，避免目录联接或符号链接造成循环及越界访问。
#>
[CmdletBinding()]
param(
    # backup 会复制并在结束后验证；verify 只检查备份数据，但仍会写运行日志。
    [ValidateSet('backup', 'verify')]
    [string]$Operation = 'backup',

    # 留空时在参数绑定完成后解析为脚本同目录下的正式配置。
    # 不能在这里直接使用 $PSScriptRoot：Windows PowerShell 5.1 可能尚未初始化它。
    [string]$ConfigPath
)

# param 块结束后 $PSScriptRoot 已可靠可用；显式传入 -ConfigPath 时保持用户值不变。
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot 'backup.config.json'
}

# 严格模式可以尽早暴露拼写错误或不存在的配置字段。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:LogPath = $null

<#
统一输出并记录日志。

日志在识别出正确 U 盘后才启用，因此“找不到目标盘”等早期错误只能显示在终端。
日志故障不能阻断备份：U 盘上的数据复制仍是主任务，日志写入失败只显示警告。
#>
function Write-Log {
    param(
        [Parameter(Mandatory)][ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level,
        [Parameter(Mandatory)][string]$Message
    )

    $line = '{0} [{1}] [{2}] {3}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Operation.ToUpperInvariant(), $Message
    switch ($Level) {
        'WARN'  { Write-Warning $Message }
        'ERROR' { Write-Host $Message -ForegroundColor Red }
        default { Write-Host $Message }
    }

    if ($script:LogPath) {
        try {
            [System.IO.File]::AppendAllText($script:LogPath, $line + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
        } catch {
            Write-Warning "Cannot write log file $($script:LogPath): $($_.Exception.Message)"
        }
    }
}

<#
日志固定放在目标盘的 <backupRoot>\logs 中，按本机日期每天一个文件。
该目录与 data 正式备份区分离，也不属于任何源目录，因此不会形成自我备份循环。
#>
function Initialize-Log {
    param([Parameter(Mandatory)][string]$BackupRoot)

    $logDirectory = Join-Path $BackupRoot 'logs'
    [System.IO.Directory]::CreateDirectory($logDirectory) | Out-Null
    $script:LogPath = Join-Path $logDirectory ('backup-{0}.log' -f (Get-Date -Format 'yyyyMMdd'))
}

# 用一个很小的 C# 辅助类型捕获 Ctrl+C；复制循环会定期读取 Requested 标志。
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

# 用专用 Win32 句柄读取源文件，并禁止该句柄更新源文件的最后访问时间。
if (-not ('BackupFileAccess' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class BackupFileAccess
{
    private const uint GENERIC_READ = 0x80000000;
    private const uint FILE_WRITE_ATTRIBUTES = 0x00000100;
    private const uint OPEN_EXISTING = 3;
    private const uint FILE_FLAG_SEQUENTIAL_SCAN = 0x08000000;

    [StructLayout(LayoutKind.Sequential)]
    private struct FILETIME
    {
        public uint Low;
        public uint High;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(
        string name, uint access, FileShare share, IntPtr security,
        uint creation, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetFileTime(
        SafeFileHandle file, IntPtr creationTime, ref FILETIME lastAccessTime, IntPtr lastWriteTime);

    public static FileStream OpenReadPreservingLastAccessTime(string path)
    {
        SafeFileHandle handle = CreateFileW(
            path, GENERIC_READ | FILE_WRITE_ATTRIBUTES,
            FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero,
            OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, IntPtr.Zero);
        if (handle.IsInvalid)
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot open source file for archival read");

        FILETIME preserve = new FILETIME { Low = 0xFFFFFFFF, High = 0xFFFFFFFF };
        if (!SetFileTime(handle, IntPtr.Zero, ref preserve, IntPtr.Zero))
        {
            int error = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new Win32Exception(error, "Cannot preserve source last-access time");
        }
        return new FileStream(handle, FileAccess.Read, 4096, false);
    }
}
'@
}

# 在目录遍历和分块复制之间调用；抛出专用异常后由主流程返回退出码 2。
function Test-Cancelled {
    if ([BackupCancellation]::Requested) {
        throw [System.OperationCanceledException]::new('Operation cancelled by user.')
    }
}

# 统一路径尾部的反斜杠，便于后面做不区分大小写的“是否位于目录内”判断。
function Get-FullPathWithSeparator {
    param([Parameter(Mandatory)][string]$Path)

    $full = if ($Path.StartsWith('\\?\') -or
        ([System.IO.Path]::IsPathRooted($Path) -and $Path.Length -ge 248)) {
        $Path
    } else {
        [System.IO.Path]::GetFullPath($Path)
    }
    if (-not $full.EndsWith([System.IO.Path]::DirectorySeparatorChar)) {
        $full += [System.IO.Path]::DirectorySeparatorChar
    }
    return $full
}

<#
把普通绝对路径转换为 Windows 扩展长度路径。
旧版 Windows PowerShell 5.1 依赖的 .NET Framework 默认受 MAX_PATH（约 260 字符）限制，
而 Win32 的 \\?\ 前缀可以让 System.IO 直接处理 NTFS 支持的长路径。
本地路径 C:\x 转成 \\?\C:\x；UNC 路径 \\server\share 转成 \\?\UNC\server\share。
#>
function ConvertTo-ExtendedPath {
    param([Parameter(Mandatory)][string]$Path)

    if ($Path.StartsWith('\\?\')) { return $Path }
    # 已经是绝对路径时直接加前缀，避免 GetFullPath 自身先被 MAX_PATH 拦截。
    $full = if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { [System.IO.Path]::GetFullPath($Path) }
    if ($full.StartsWith('\\')) {
        return '\\?\UNC\' + $full.Substring(2)
    }
    return '\\?\' + $full
}

# 日志和错误信息使用普通路径，避免扩展路径前缀影响可读性。
function ConvertTo-DisplayPath {
    param([Parameter(Mandatory)][string]$Path)

    if ($Path.StartsWith('\\?\UNC\')) { return '\\' + $Path.Substring(8) }
    if ($Path.StartsWith('\\?\')) { return $Path.Substring(4) }
    return $Path
}

# Path.Combine 只拼接字符串，不经过 PowerShell 文件系统提供程序，适合尚不存在的长路径。
function Join-FileSystemPath {
    param(
        [Parameter(Mandatory)][string]$BasePath,
        [Parameter(Mandatory)][AllowEmptyString()][string]$ChildPath
    )

    if ([string]::IsNullOrEmpty($ChildPath)) { return $BasePath }
    return [System.IO.Path]::Combine($BasePath, $ChildPath)
}

# 备份根目录和映射目标只能是相对路径，禁止通过绝对路径或 .. 逃逸目标盘。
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

<#
读取并验证 JSON 配置。
这里仅验证不依赖磁盘状态的结构；源目录是否存在、目标盘是否接入在执行阶段检查。
#>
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

<#
遍历当前可用盘符并执行三重身份校验：NTFS、卷标、根目录标识文件。
盘符本身不作为身份依据，所以 U 盘从 E: 变为 F: 不影响使用。
#>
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

<#
使用显式栈递归枚举源目录。
与 Get-ChildItem -Recurse 相比，这种写法可以单独记录某个无权限目录并继续处理其他目录。
隐藏项目会被正常返回；重解析点会跳过，防止联接点循环或超出用户配置的范围。
#>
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
                        Write-Log -Level WARN -Message "Skipped reparse-point directory: $($item.FullName)"
                    } else {
                        $pending.Push($item)
                    }
                } elseif ($item -is [System.IO.FileInfo]) {
                    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                        Write-Log -Level WARN -Message "Skipped reparse-point file: $($item.FullName)"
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

# 从完整路径去掉源根目录前缀，得到目标端需要保持的相对目录结构。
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

function Get-ArchivedMetadata {
    param([Parameter(Mandatory)][System.IO.FileSystemInfo]$Source)

    return [pscustomobject]@{
        CreationTimeUtc   = $Source.CreationTimeUtc
        LastWriteTimeUtc  = $Source.LastWriteTimeUtc
        LastAccessTimeUtc = $Source.LastAccessTimeUtc
        Attributes        = $Source.Attributes
    }
}

function Set-ArchivedMetadata {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Metadata,
        [switch]$Directory
    )

    $extendedPath = ConvertTo-ExtendedPath $Path
    $currentAttributes = [System.IO.File]::GetAttributes($extendedPath)
    if (($currentAttributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
        [System.IO.File]::SetAttributes($extendedPath, $currentAttributes -band (-bnot [System.IO.FileAttributes]::ReadOnly))
    }
    if ($Directory) {
        [System.IO.Directory]::SetCreationTimeUtc($extendedPath, $Metadata.CreationTimeUtc)
        [System.IO.Directory]::SetLastWriteTimeUtc($extendedPath, $Metadata.LastWriteTimeUtc)
    } else {
        [System.IO.File]::SetCreationTimeUtc($extendedPath, $Metadata.CreationTimeUtc)
        [System.IO.File]::SetLastWriteTimeUtc($extendedPath, $Metadata.LastWriteTimeUtc)
        [System.IO.File]::SetLastAccessTimeUtc($extendedPath, $Metadata.LastAccessTimeUtc)
    }
    [System.IO.File]::SetAttributes($extendedPath, $Metadata.Attributes)
}

function Test-ArchivedMetadata {
    param(
        [Parameter(Mandatory)]$Expected,
        [Parameter(Mandatory)][System.IO.FileSystemInfo]$Actual,
        [switch]$Directory
    )

    $Actual.Refresh()
    return $Actual.Exists -and
        $Actual.CreationTimeUtc.Ticks -eq $Expected.CreationTimeUtc.Ticks -and
        $Actual.LastWriteTimeUtc.Ticks -eq $Expected.LastWriteTimeUtc.Ticks -and
        ($Directory -or $Actual.LastAccessTimeUtc.Ticks -eq $Expected.LastAccessTimeUtc.Ticks) -and
        $Actual.Attributes -eq $Expected.Attributes
}

function Test-FileMatches {
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$Source,
        [Parameter(Mandatory)][string]$Destination
    )

    $Source.Refresh()
    $destinationPath = ConvertTo-ExtendedPath $Destination
    if (-not [System.IO.File]::Exists($destinationPath)) {
        return $false
    }
    $target = [System.IO.FileInfo]::new($destinationPath)
    return $Source.Length -eq $target.Length -and
        (Test-ArchivedMetadata -Expected (Get-ArchivedMetadata -Source $Source) -Actual $target)
}

<#
把一个源文件分块写入本次会话的临时区。
1 MB 分块让脚本能在大文件复制期间响应 Ctrl+C；Flush(true) 要求系统把缓冲写到底层设备。
复制前后再次读取源文件元数据，避免把复制过程中发生变化的内容当成成功结果。
#>
function Copy-ToTemporaryFile {
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$Source,
        [Parameter(Mandatory)][string]$TemporaryPath,
        [Parameter(Mandatory)]$Metadata
    )

    $temporaryFilePath = ConvertTo-ExtendedPath $TemporaryPath
    $beforeLength = $Source.Length
    $beforeTime = $Source.LastWriteTimeUtc
    [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($temporaryFilePath)) | Out-Null

    $input = $null
    $output = $null
    try {
        $input = [BackupFileAccess]::OpenReadPreservingLastAccessTime($Source.FullName)
        $output = [System.IO.File]::Open($temporaryFilePath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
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
        throw "Source changed while being copied: $(ConvertTo-DisplayPath $Source.FullName)"
    }

    Set-ArchivedMetadata -Path $temporaryFilePath -Metadata $Metadata
    $temporary = [System.IO.FileInfo]::new($temporaryFilePath)
    if ($temporary.Length -ne $beforeLength -or
        -not (Test-ArchivedMetadata -Expected $Metadata -Actual $temporary)) {
        throw "Temporary file verification failed: $(ConvertTo-DisplayPath $Source.FullName)"
    }
}

<#
把已经验证的临时文件提交到正式备份区。
新文件使用同卷 Move；已有文件使用 Replace，避免先删除旧文件形成空窗期。
旧版本只短暂进入当前 .staging 会话，替换成功后立即删除，不形成历史版本。
#>
function Commit-TemporaryFile {
    param(
        [Parameter(Mandatory)][string]$TemporaryPath,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)]$Metadata
    )

    $temporaryFilePath = ConvertTo-ExtendedPath $TemporaryPath
    $destinationPath = ConvertTo-ExtendedPath $Destination
    $parent = [System.IO.Path]::GetDirectoryName($destinationPath)
    [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    if ([System.IO.File]::Exists($destinationPath)) {
        $oldAttributes = [System.IO.File]::GetAttributes($destinationPath)
        try {
            if (($oldAttributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                [System.IO.File]::SetAttributes($destinationPath, $oldAttributes -band (-bnot [System.IO.FileAttributes]::ReadOnly))
            }
            $replacedFile = $temporaryFilePath + '.replaced'
            [System.IO.File]::Replace($temporaryFilePath, $destinationPath, $replacedFile)
            [System.IO.File]::SetAttributes($replacedFile, [System.IO.FileAttributes]::Normal)
            [System.IO.File]::Delete($replacedFile)
        } catch {
            if ([System.IO.File]::Exists($destinationPath)) {
                [System.IO.File]::SetAttributes($destinationPath, $oldAttributes)
            }
            throw
        }
    } else {
        [System.IO.File]::Move($temporaryFilePath, $destinationPath)
    }
    # ReplaceFile 会保留旧目标的创建时间等元数据，因此提交后必须再次显式恢复源元数据。
    Set-ArchivedMetadata -Path $destinationPath -Metadata $Metadata
    $committed = [System.IO.FileInfo]::new($destinationPath)
    if (-not (Test-ArchivedMetadata -Expected $Metadata -Actual $committed)) {
        throw "Committed file metadata verification failed: $(ConvertTo-DisplayPath $destinationPath)"
    }
}

<#
清理异常退出遗留的会话目录。
只处理超过 24 小时且包含本工具所有权标识的目录；未知目录一律保留并报警。
#>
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
            Write-Log -Level INFO -Message "Removed stale staging session: $($directory.Name)"
        } else {
            Write-Log -Level WARN -Message "Ignored unknown directory in staging area: $($directory.FullName)"
        }
    }
}

<#
删除本次会话临时目录前再次验证路径边界和所有权文件。
这是脚本唯一会递归删除内容的位置，正式 data 和 logs 目录不会传入此函数。
#>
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
        Write-Log -Level WARN -Message "Staging directory failed the safety check and was not removed: $SessionPath"
        return
    }
    # Remove-Item 在 Windows PowerShell 5.1 下仍受 MAX_PATH 限制，改用扩展路径递归删除。
    [System.IO.Directory]::Delete((ConvertTo-ExtendedPath $SessionPath), $true)
}

<#
只读验证 data 正式备份区。
验证方向是“每个当前源文件在目标中都有一致副本”；目标端额外的旧文件符合安全增量策略，
因此既不删除，也不计为错误。函数本身不改 data，但调用期间会追加运行日志。
#>
function Invoke-Verify {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$DataRoot
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    $checked = 0
    foreach ($mapping in $Config.sources) {
        Test-Cancelled
        $sourceRoot = [System.IO.DirectoryInfo]::new((ConvertTo-ExtendedPath ([string]$mapping.path)))
        if (-not $sourceRoot.Exists) {
            $errors.Add("Source directory does not exist: $(ConvertTo-DisplayPath $sourceRoot.FullName)")
            continue
        }
        $sourcePrefix = Get-FullPathWithSeparator $sourceRoot.FullName
        $destinationRoot = Join-FileSystemPath $DataRoot ([string]$mapping.destination)
        $items = Get-SourceItems -Root $sourceRoot -Errors $errors
        foreach ($file in $items.Files) {
            Test-Cancelled
            $relative = Get-RelativePath -RootWithSeparator $sourcePrefix -FullPath $file.FullName
            $destination = Join-FileSystemPath $destinationRoot $relative
            $checked++
            if (-not (Test-FileMatches -Source $file -Destination $destination)) {
                $errors.Add("Missing or different: $(ConvertTo-DisplayPath $file.FullName) -> $destination")
            }
        }
        foreach ($directory in $items.Directories) {
            Test-Cancelled
            $relative = if ($directory.FullName -eq $sourceRoot.FullName) { '' } else {
                Get-RelativePath -RootWithSeparator $sourcePrefix -FullPath $directory.FullName
            }
            $destination = Join-FileSystemPath $destinationRoot $relative
            $checked++
            $target = [System.IO.DirectoryInfo]::new((ConvertTo-ExtendedPath $destination))
            if (-not (Test-ArchivedMetadata -Expected (Get-ArchivedMetadata -Source $directory) -Actual $target -Directory)) {
                $errors.Add("Missing or different directory metadata: $(ConvertTo-DisplayPath $directory.FullName) -> $destination")
            }
        }
    }

    Write-Log -Level INFO -Message "Verification complete: checked $checked file(s), found $($errors.Count) issue(s)."
    foreach ($message in $errors) { Write-Log -Level WARN -Message $message }
    return $errors.Count -eq 0
}

<#
执行安全增量备份：枚举目录、创建空目录、跳过一致文件、分阶段提交变化文件。
单个文件失败不会阻断其余文件，但最终结果会是 INCOMPLETE（退出码 3）。
#>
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
    $directoryArchives = [System.Collections.Generic.List[object]]::new()
    $copied = 0
    $skipped = 0
    try {
        foreach ($mapping in $Config.sources) {
            Test-Cancelled
            $sourceRoot = [System.IO.DirectoryInfo]::new((ConvertTo-ExtendedPath ([string]$mapping.path)))
            if (-not $sourceRoot.Exists) {
                $errors.Add("Source directory does not exist: $(ConvertTo-DisplayPath $sourceRoot.FullName)")
                continue
            }
            $sourcePrefix = Get-FullPathWithSeparator $sourceRoot.FullName
            $destinationRoot = Join-FileSystemPath $DataRoot ([string]$mapping.destination)
            $temporaryRoot = Join-FileSystemPath $sessionPath ([string]$mapping.destination)
            $items = Get-SourceItems -Root $sourceRoot -Errors $errors

            foreach ($directory in $items.Directories) {
                $relative = if ($directory.FullName -eq $sourceRoot.FullName) { '' } else {
                    Get-RelativePath -RootWithSeparator $sourcePrefix -FullPath $directory.FullName
                }
                $destinationDirectory = Join-FileSystemPath $destinationRoot $relative
                $directoryArchives.Add([pscustomobject]@{
                    Source      = $directory.FullName
                    Destination = $destinationDirectory
                    Metadata    = Get-ArchivedMetadata -Source $directory
                })
                [System.IO.Directory]::CreateDirectory((ConvertTo-ExtendedPath $destinationDirectory)) | Out-Null
            }

            foreach ($file in $items.Files) {
                Test-Cancelled
                $relative = Get-RelativePath -RootWithSeparator $sourcePrefix -FullPath $file.FullName
                $destination = Join-FileSystemPath $destinationRoot $relative
                if (Test-FileMatches -Source $file -Destination $destination) {
                    $skipped++
                    continue
                }

                $temporary = (Join-FileSystemPath $temporaryRoot $relative) + '.partial'
                try {
                    $metadata = Get-ArchivedMetadata -Source $file
                    Copy-ToTemporaryFile -Source $file -TemporaryPath $temporary -Metadata $metadata
                    Commit-TemporaryFile -TemporaryPath $temporary -Destination $destination -Metadata $metadata
                    $copied++
                    Write-Log -Level INFO -Message "Backed up: $(ConvertTo-DisplayPath $file.FullName) -> $destination"
                } catch [System.OperationCanceledException] {
                    throw
                } catch {
                    $errors.Add("Backup failed $(ConvertTo-DisplayPath $file.FullName): $($_.Exception.Message)")
                }
            }
        }

        # 创建子项会改变父目录时间，所以必须在所有文件提交后从最深层目录向上恢复元数据。
        foreach ($archive in ($directoryArchives | Sort-Object { $_.Destination.Length } -Descending)) {
            Test-Cancelled
            try {
                Set-ArchivedMetadata -Path $archive.Destination -Metadata $archive.Metadata -Directory
                $target = [System.IO.DirectoryInfo]::new((ConvertTo-ExtendedPath $archive.Destination))
                if (-not (Test-ArchivedMetadata -Expected $archive.Metadata -Actual $target -Directory)) {
                    throw 'Directory metadata verification failed.'
                }
            } catch {
                $errors.Add("Directory metadata backup failed $(ConvertTo-DisplayPath $archive.Source): $($_.Exception.Message)")
            }
        }
    } finally {
        Remove-StagingSession -SessionPath $sessionPath -StagingRoot $StagingRoot
    }

    Write-Log -Level INFO -Message "Copy phase complete: copied $copied, skipped $skipped, failed $($errors.Count)."
    foreach ($message in $errors) { Write-Log -Level WARN -Message $message }
    if ($errors.Count -gt 0) { return $false }

    if ($null -eq $Config.verifyAfterBackup -or [bool]$Config.verifyAfterBackup) {
        return Invoke-Verify -Config $Config -DataRoot $DataRoot
    }
    return $true
}

# 主流程只负责装配路径、执行最后一道边界检查，并把结果映射为稳定的退出码。
$exitCode = 1
try {
    $config = Get-BackupConfig -Path $ConfigPath
    $driveRoot = Find-TargetDrive -Target $config.target
    $backupRoot = Join-Path $driveRoot ([string]$config.target.backupRoot)
    $dataRoot = Join-Path $backupRoot 'data'
    $stagingRoot = Join-Path $backupRoot '.staging'

    # 即使配置写错，也不能让脚本把目标目录当成源递归备份，或把目标建在源目录内部。
    foreach ($mapping in $config.sources) {
        $sourceFull = Get-FullPathWithSeparator ([string]$mapping.path)
        $targetFull = Get-FullPathWithSeparator $backupRoot
        if ($sourceFull.StartsWith($targetFull, [System.StringComparison]::OrdinalIgnoreCase) -or
            $targetFull.StartsWith($sourceFull, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Source and backup directories must not contain each other: $($mapping.path)"
        }
    }

    Initialize-Log -BackupRoot $backupRoot
    Write-Log -Level INFO -Message "START config=$([System.IO.Path]::GetFullPath($ConfigPath))"
    Write-Log -Level INFO -Message "Target drive: $driveRoot (label: $($config.target.volumeLabel), file system: NTFS)"
    if ($Operation -eq 'verify') {
        $success = Invoke-Verify -Config $config -DataRoot $dataRoot
    } else {
        # backup 才需要创建正式数据区和临时区；verify 不会修改这两个目录。
        [System.IO.Directory]::CreateDirectory($dataRoot) | Out-Null
        [System.IO.Directory]::CreateDirectory($stagingRoot) | Out-Null
        $success = Invoke-Backup -Config $config -DataRoot $dataRoot -StagingRoot $stagingRoot
    }
    $exitCode = if ($success) { 0 } else { 3 }
} catch [System.OperationCanceledException] {
    Write-Log -Level WARN -Message 'Operation cancelled. Committed files remain valid; unfinished staging files were removed.'
    $exitCode = 2
} catch {
    Write-Log -Level ERROR -Message $_.Exception.Message
    $exitCode = 1
}

Write-Log -Level INFO -Message "END exitCode=$exitCode"
exit $exitCode
