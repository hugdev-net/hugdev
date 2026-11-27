# VS Code 通过 SSH 远程开发与调试

以 Windows 本地连接 Linux 服务器为例：本地显示 VS Code 界面，代码、终端、运行环境和调试进程位于远程服务器。

## 1. 准备 SSH 连接

服务器需要运行 SSH 服务。本地先在 PowerShell 中验证连接，替换用户名、IP 和端口：

```powershell
ssh -p 22 user@192.168.1.100
```

在本地 VS Code 安装微软的 **Remote - SSH** 扩展。

## 2. 配置并连接服务器

1. 在 VS Code 中按 `Ctrl+Shift+P`，执行 **Remote-SSH: Connect to Host...**。
2. 在弹出的主机列表中选择 **Add New SSH Host...（添加新的 SSH 主机）**，输入前面验证成功的连接命令，例如：

   ```powershell
   ssh -p 22 user@192.168.1.100
   ```

3. 按提示选择保存配置的文件。Windows 通常选择当前用户的 `C:\Users\你的用户名\.ssh\config`，VS Code 会自动写入主机配置。
4. 添加成功后，再次执行 **Remote-SSH: Connect to Host...**，选择刚添加的主机；按提示选择远程系统类型（本例为 **Linux**），并完成身份验证。首次连接时确认服务器指纹与预期一致，再继续。

首次连接会自动安装 VS Code Server；成功后左下角显示 SSH 主机名称。

如需给主机设置易记的别名，可执行 **Remote-SSH: Open SSH Configuration File...**，选择刚才保存的配置文件，将对应条目的 `Host` 改为 `dev-server`，例如：

```sshconfig
Host dev-server
    HostName 192.168.1.100
    User user
    Port 22
```

如使用密钥登录，在配置中添加实际私钥路径：

```sshconfig
    IdentityFile C:/Users/你的用户名/.ssh/id_ed25519
```

保存后，连接列表中即可选择 `dev-server`；以后连接直接从该列表选择主机即可。

## 3. 打开项目与开发

在远程窗口选择 **文件 → 打开文件夹**，打开服务器上的项目，例如 `/home/user/projects/my-app`。

- 修改文件会直接保存到服务器。
- 新建终端执行的是远程命令。
- Node.js、Python、Java 等运行环境和项目依赖需要安装在服务器上。
- 语言和调试扩展按扩展面板提示选择 **安装到 SSH: dev-server**。

## 4. 断点调试

1. 在远程窗口安装对应语言的调试扩展。
2. 在代码行号左侧设置断点。
3. 打开 **运行和调试**，选择运行环境，必要时创建 `.vscode/launch.json`。
4. 按 `F5` 启动，查看变量、调用栈并单步执行。

`launch.json` 的程序路径和工作目录对应远程项目。启动程序使用 `launch`；调试已经运行的进程使用对应语言的 `attach` 配置，具体配置取决于语言和启动方式。

## 5. 访问远程 Web 服务

例如项目在服务器上监听 `3000` 端口：

1. 在 VS Code 的 **端口（Ports）** 面板选择 **转发端口**。
2. 输入 `3000`。
3. 在本地浏览器打开面板显示的转发地址，通常为 `http://localhost:3000`；若本地端口被占用，以面板地址为准。

## 常见排查

- SSH 无法连接：先检查命令行 SSH 是否成功，以及地址、端口、账户和认证方式。
- 命令行可连接但 VS Code 失败：查看 **输出 → Remote - SSH** 日志，确认使用的 SSH 配置和密钥。
- VS Code Server 启动异常：可执行 **Remote-SSH: Kill VS Code Server on Host...** 后重新连接；该操作会中断相关远程会话。

参考：[官方 Remote - SSH 文档](https://code.visualstudio.com/docs/remote/ssh)、[官方连接教程](https://code.visualstudio.com/docs/remote/ssh-tutorial)。
