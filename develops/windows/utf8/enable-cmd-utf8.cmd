@echo off
setlocal
rem Persist UTF-8 for the current user. Keep the existing AutoRun and its type.
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command ^
 "$ErrorActionPreference='Stop'; try { $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Microsoft\Command Processor'); try { $names=$key.GetValueNames(); $old=$key.GetValue('AutoRun','',[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames); $kind=[Microsoft.Win32.RegistryValueKind]::String; if ($names -contains 'AutoRun') { $kind=$key.GetValueKind('AutoRun'); if ($kind -notin @([Microsoft.Win32.RegistryValueKind]::String,[Microsoft.Win32.RegistryValueKind]::ExpandString)) { throw 'AutoRun is not a string; no change made.' } }; $prefix='@chcp 65001 >nul & '; if ($old -eq $prefix) { $key.SetValue('AutoRun','@chcp 65001 >nul',$kind) } elseif ($old -ne '@chcp 65001 >nul' -and -not $old.StartsWith($prefix)) { if ($names -notcontains 'AutoRun.BeforeUtf8') { $key.SetValue('AutoRun.BeforeUtf8',$old,$kind) }; $updated='@chcp 65001 >nul'; if (-not [string]::IsNullOrWhiteSpace($old)) { $updated=$prefix+$old }; $key.SetValue('AutoRun',$updated,$kind) } } finally { $key.Dispose() }; Write-Host 'CMD UTF-8 installed for the current user. New CMD windows will use code page 65001.' } catch { Write-Error $_; exit 1 }"
if errorlevel 1 exit /b 1
endlocal
chcp 65001 >nul
exit /b 0
