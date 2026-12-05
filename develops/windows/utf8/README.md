# Windows 11 终端永久使用 UTF-8

在需要配置的 Windows 用户账户下分别执行以下两个脚本，无需管理员权限。
配置保存在当前用户的注册表和 PowerShell 启动文件中，重启后仍有效。
两个脚本均可重复执行，不依赖本仓库的绝对路径，配置后可以移动或删除脚本。

## 运行

在 CMD 中切换到本目录，执行：

```bat
enable-cmd-utf8.cmd
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\enable-powershell-utf8.ps1"
```

也可以在 PowerShell 中执行：

```powershell
.\enable-cmd-utf8.cmd
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\enable-powershell-utf8.ps1"
```

执行成功后，关闭旧窗口并重新打开 CMD、Windows PowerShell 或 PowerShell 7。
无需重启系统。安装命令中的 Bypass 仅对安装进程有效；PowerShell 脚本会在需要时
把当前用户的执行策略设为 RemoteSigned，以允许后续加载本地 profile。
受组织策略限制时会报错，不会绕过组织策略。

## 验证

在新开的 CMD 和 PowerShell 窗口中分别执行：

```text
chcp
```

应显示活动代码页为 `65001`。在 PowerShell 中还可以验证：

```powershell
[Console]::InputEncoding.CodePage
[Console]::OutputEncoding.CodePage
$OutputEncoding.CodePage
$PSDefaultParameterValues['*:Encoding']
```

前三项应为 `65001`，最后一项应为 `utf8`。

## 配置内容

- CMD：在 `HKCU\Software\Microsoft\Command Processor` 的 `AutoRun` 前添加
  `@chcp 65001 >nul`；有原有命令时才用 ` & ` 连接，保留原有命令和注册表字符串类型。
  重新执行也会修复旧版本在空配置时写入的末尾多余 ` & `。
  首次改动时将原值保存为同一键下的 `AutoRun.BeforeUtf8`。
- PowerShell：在用户 Documents（包括系统重定向后的目录）下的
  `WindowsPowerShell\profile.ps1` 和 `PowerShell\profile.ps1` 添加带标记的配置块，
  并处理执行安装脚本的 PowerShell 自身的 `CurrentUserAllHosts` profile。
  已有文件首次修改前备份为 `profile.ps1.before-utf8.bak`。
  设置控制台输入、输出、传递给外部程序的管道编码，以及支持 Encoding 参数的命令默认编码。
  Windows PowerShell 5.1 的 `utf8` 写文件会带 BOM，PowerShell 7 的 `utf8` 默认不带 BOM。
- 重复执行不会重复添加命令或配置块，也不会覆盖首次备份。

## 适用范围

这是当前用户的终端启动配置，不会修改系统区域设置、其他用户账户或已有文件的编码。
CMD 使用 `/d` 启动、PowerShell 使用 `-NoProfile` 启动时，不加载对应配置。
其他 profile、终端启动命令或程序随后主动修改代码页时，以后执行的设置为准。
CMD 的 `/u` 输出模式、程序自身固定的编码，以及脚本显式指定的文件编码也有各自的行为。
因此不能仅凭 `chcp 65001` 保证所有旧程序或旧编码文件都兼容 UTF-8。

已有 PowerShell profile 应为 UTF-8 或带 BOM 的 Unicode 文件；无 BOM 的其他编码文件应先转换。
PowerShell profile 中的其他设置会保留，但后续执行的 host 专用 profile 仍可以覆盖这些默认值。

机制参考：[CMD AutoRun](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/cmd)、
[PowerShell 字符编码](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_character_encoding)。

## 恢复

CMD：在注册表编辑器中将 `AutoRun.BeforeUtf8` 的内容和类型恢复到 `AutoRun`；
如果原值为空，也可以删除 `AutoRun`。随后删除备份值 `AutoRun.BeforeUtf8`。

PowerShell：删除各 profile 内从 `# BEGIN hugdev UTF-8` 到 `# END hugdev UTF-8` 的配置块，
或在确认备份后没有新增配置的情况下恢复 `.before-utf8.bak`。
执行策略单独管理，脚本不备份或自动恢复执行策略。

## 验证记录

已检查脚本语法，并在临时目录验证 PowerShell 配置连续执行两次内容不变、保留原配置、
生成备份及输入/输出/管道编码为 UTF-8。没有在开发机器执行永久安装，
后续已执行 CMD 注册表安装及重复安装，并从代码页 437 启动子 CMD，验证自动切换为 65001。
重启后的实机验收需在目标 Windows 用户下按上述步骤进行。
