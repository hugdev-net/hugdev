# RocketMQ HA 监听地址 Agent

保留官方 RocketMQ 安装包，通过启动时 Java Agent 将 HA 地址构造从 `InetSocketAddress(port)` 改为 `InetSocketAddress(ip, port)`，并检查当前 JVM 的实际监听地址。用于 Linux（包括麒麟 aarch64）、Java 8 及以上环境。

源码定位基于 RocketMQ 5.3.2；5.5.1 的目标结构也相同，但本工程尚未完成真实 RocketMQ 启动和复制验证。未来版本按结构匹配，不按版本号放行；结构匹配不代表业务兼容已经验收。每次升级都必须重新进行下面的环境验收。

本机验证记录：使用 JDK 21 的 `javac --release 8` 和本机缓存的 Javassist 3.27.0-GA 完成源码编译检查；这不等于 POM 指定依赖的完整构建。Maven 打包因缓存写入限制、依赖仓库连接失败未完成，未生成可交付 JAR；Linux /proc 检查和实际字节码转换仍待环境验证。

## 打包

准备 JDK 8 或以上和 Maven 3.6.3 或以上；首次构建需能访问 Maven 仓库（或预先准备离线依赖）。建议使用与生产一致的 JDK 8 编译。

Linux：

```bash
bash build.sh
```

Windows PowerShell：

```powershell
./build.ps1
```

或直接在本目录执行 `mvn clean package`。产物为 `target/ha-bind-agent-1.0.0.jar`，已包含并重定位 Javassist，无需另拷依赖。不要部署 `original-ha-bind-agent-1.0.0.jar`。

## 使用

将产物拷贝到 `/opt/xmail/rocketmq-agent/ha-bind-agent.jar`，在现有 Broker 的 **Java 命令中、主类之前**添加：

```bash
-javaagent:/opt/xmail/rocketmq-agent/ha-bind-agent.jar \
-Drocketmq.ha.bindAddress=192.168.189.93 \
-Drocketmq.ha.port=10912 \
-Drocketmq.ha.checkTimeoutSeconds=120
```

这四项是 Java 启动参数，不写入 broker.conf。保留现有 `-Djava.net.preferIPv4Stack=true`。沿用原来的启动脚本、classpath、JVM 参数和 Broker 主类；仅增加上述参数。不要假设 JAVA_OPTS 环境变量必然被现有启动脚本采用，应检查最终进程命令行。

`broker.conf` 保留以下配置，注释独占一行：

```properties
brokerIP1=192.168.189.93
brokerIP2=192.168.189.93
bindAddress=192.168.189.93
listenPort=10911
haListenPort=10912
```

每台节点设置自己的 IP。Agent 的端口参数只用于检查，不会修改 RocketMQ 的 haListenPort，二者必须一致。不需要重新打包或替换任何 RocketMQ JAR。

## 行为与失败策略

- 必填：`rocketmq.ha.bindAddress`，必须是本机接口上的 IPv4 字面地址，拒绝通配和组播地址。
- 可选：`rocketmq.ha.port`，默认 10912；`rocketmq.ha.checkTimeoutSeconds`，默认 120，范围 1–3600 秒。
- 精确匹配 `DefaultHAService$AcceptSocketService` 的构造函数签名，并要求其中恰好一个 `new InetSocketAddress(int)`。只修改该调用，不修改出站连接或其他端口。
- 转换异常、结构不匹配、配置异常时，打印错误并调用 `Runtime.halt(78)` 终止整个 Broker JVM。不会仅抛出转换异常然后放行原始类。
- 守护线程每 500ms 读取 `/proc/self/fd` 和 `/proc/self/net/tcp{,6}`，通过 socket inode 关联本进程监听。发现错误地址立即退出；未监听则等至超时退出。IPv6 监听也会被拒绝。
- 只有补丁已应用、检测到指定 IP 的监听、且该进程该端口没有其他地址监听时，输出 `PASS` 并结束检查线程。
- 无法读取必需的 /proc 信息时退出；只允许启动时 `-javaagent`，不支持动态 attach。
- 这是一次启动检查，不持续监控。新版本绕过旧类时可能短暂监听错误地址，然后被检查线程终止。首次检查通过后的监听变化不在本插件范围内。
- `halt` 不执行关闭钩子，请只在维护窗口启用并预留故障恢复；检查期间启动失败可能触发强制退出。
- 多 Agent 或其他字节码工具可能再次改变类行为，必须在最终实际启动组合下验证。

## 研发环境验收（待执行）

1. 使用真实 5.3.2、生产同款 JDK 8 和麒麟环境打包并启动，保存 `[ha-bind-agent]` 日志。
2. 在 120 秒内必须同时看到 `HA constructor patched` 和 `PASS`；只看到前者不代表验收通过。
3. `ss -lntp | grep ':10912'` 应显示 `192.168.189.93:10912` 且 PID 属于当前 Broker，不得有 0.0.0.0 或 IPv6 通配监听。
4. 检查 10909/10911 仍正常，完成消息收发、主从连接、复制追赶和重启验证。
5. 缺失 IP、非本机 IP 应退出 78；检查端口故意设错，应超时退出 78。退出测试仅在独立测试环境进行。
6. 每个后续 RocketMQ 版本重复验收；尤其核查目标类不再加载、目标结构变化时是否正确拒绝启动。

回滚：移除新增的 `-javaagent` 和三个自定义属性后重启，恢复官方包原生行为（10912 可能重新监听通配地址）。

## 源码依据

- [5.3.2 HA 构造及 bind](https://github.com/apache/rocketmq/blob/rocketmq-all-5.3.2/store/src/main/java/org/apache/rocketmq/store/ha/DefaultHAService.java#L265-L278)
- [5.5.1 对应实现](https://github.com/apache/rocketmq/blob/rocketmq-all-5.5.1/store/src/main/java/org/apache/rocketmq/store/ha/DefaultHAService.java#L271-L284)
