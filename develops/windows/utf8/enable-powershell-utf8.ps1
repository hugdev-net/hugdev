# Run in Windows PowerShell 5.1 or PowerShell 7; no administrator needed.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

# Profiles cannot run under Restricted or AllSigned without additional setup.
$policies = Get-ExecutionPolicy -List
foreach ($scope in 'MachinePolicy', 'UserPolicy') {
    $policy = ($policies | Where-Object Scope -eq $scope).ExecutionPolicy
    if ($policy -in 'Restricted', 'AllSigned') {
        throw "Group policy ($scope=$policy) prevents unsigned profiles. Contact your administrator."
    }
}
if ((Get-ExecutionPolicy -Scope CurrentUser) -notin 'RemoteSigned', 'Unrestricted', 'Bypass') {
    Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force
}

$begin = '# BEGIN hugdev UTF-8'
$end = '# END hugdev UTF-8'
$block = @'
# BEGIN hugdev UTF-8
$global:OutputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
if ($null -eq $global:PSDefaultParameterValues) { $global:PSDefaultParameterValues = @{} }
$global:PSDefaultParameterValues['*:Encoding'] = 'utf8'
# END hugdev UTF-8
'@
$documents = [Environment]::GetFolderPath('MyDocuments')
if ([string]::IsNullOrWhiteSpace($documents)) { throw 'Cannot resolve the Documents folder.' }
$paths = @(
    (Join-Path $documents 'WindowsPowerShell\profile.ps1'),
    (Join-Path $documents 'PowerShell\profile.ps1'),
    $PROFILE.CurrentUserAllHosts
) | Select-Object -Unique

foreach ($path in $paths) {
    $content = ''
    if (Test-Path -LiteralPath $path) {
        # StreamReader detects BOM; default to UTF-8 for existing BOM-less files.
        $content = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    }
    $pattern = '(?ms)^' + [regex]::Escape($begin) + '\r?\n.*?^' + [regex]::Escape($end) + '[^\S\r\n]*(?:\r?\n|$)'
    if ($content.Contains($begin) -and -not [regex]::IsMatch($content, $pattern)) {
        throw "Incomplete UTF-8 marker in $path; repair it before retrying."
    }
    $updated = [regex]::Replace($content, $pattern, '').TrimEnd("`r", "`n")
    if ($updated.Length -gt 0) { $updated += "`r`n`r`n" }
    $updated += $block.Replace("`r`n", "`n").Replace("`n", "`r`n") + "`r`n"
    if ($updated -ne $content) {
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) | Out-Null
        if ((Test-Path -LiteralPath $path) -and -not (Test-Path -LiteralPath "$path.before-utf8.bak")) {
            Copy-Item -LiteralPath $path -Destination "$path.before-utf8.bak"
        }
        # BOM is required for Windows PowerShell 5.1 to read non-ASCII reliably.
        [IO.File]::WriteAllText($path, $updated, [Text.UTF8Encoding]::new($true))
    }
    Write-Host "Configured: $path"
}
Invoke-Expression $block
Write-Host 'PowerShell UTF-8 installed for the current user (5.1 and 7). Open a new window to verify.'
