package com.xmail.rocketmq.agent;

import java.io.ByteArrayInputStream;
import java.lang.instrument.ClassFileTransformer;
import java.lang.instrument.Instrumentation;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.ProtectionDomain;
import java.util.*;
import javassist.*;
import javassist.expr.ExprEditor;
import javassist.expr.NewExpr;

/** Startup-only agent. Any failed requirement terminates the entire Broker JVM. */
public final class HaBindAgent {
    private static final String TARGET = "org/apache/rocketmq/store/ha/DefaultHAService$AcceptSocketService";
    private static volatile boolean patched;

    public static void premain(String arguments, Instrumentation instrumentation) {
        try {
            if (!System.getProperty("os.name", "").toLowerCase(Locale.ROOT).contains("linux")) {
                throw new IllegalStateException("Linux /proc is required");
            }
            final String ip = System.getProperty("rocketmq.ha.bindAddress", "");
            if (!ip.matches("[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+")) {
                throw new IllegalArgumentException("rocketmq.ha.bindAddress must be a literal IPv4 address");
            }
            final InetAddress address = InetAddress.getByName(ip);
            if (address.isAnyLocalAddress() || address.isMulticastAddress()
                    || NetworkInterface.getByInetAddress(address) == null) {
                throw new IllegalArgumentException("Bind address must belong to a local interface: " + ip);
            }
            final int port = Integer.parseInt(System.getProperty("rocketmq.ha.port", "10912"));
            final long timeout = Long.parseLong(System.getProperty("rocketmq.ha.checkTimeoutSeconds", "120"));
            if (port < 1 || port > 65535 || timeout < 1 || timeout > 3600) {
                throw new IllegalArgumentException("Invalid port or timeout (1..3600 seconds)");
            }
            for (Class<?> loaded : instrumentation.getAllLoadedClasses()) {
                if (loaded.getName().equals(TARGET.replace('/', '.'))) {
                    throw new IllegalStateException("Target was loaded before agent installation");
                }
            }
            instrumentation.addTransformer(new ClassFileTransformer() {
                @Override
                public byte[] transform(ClassLoader loader, String name, Class<?> redefining,
                                        ProtectionDomain domain, byte[] bytes) {
                    if (!TARGET.equals(name)) return null;
                    CtClass type = null;
                    try {
                        ClassPool pool = new ClassPool(false);
                        pool.appendSystemPath();
                        if (loader != null) pool.insertClassPath(new LoaderClassPath(loader));
                        type = pool.makeClass(new ByteArrayInputStream(bytes));
                        CtConstructor constructor = type.getConstructor(
                            "(Lorg/apache/rocketmq/store/ha/DefaultHAService;Lorg/apache/rocketmq/store/config/MessageStoreConfig;)V");
                        final int[] matches = {0};
                        constructor.instrument(new ExprEditor() {
                            @Override public void edit(NewExpr expression) throws CannotCompileException {
                                if ("java.net.InetSocketAddress".equals(expression.getClassName())
                                        && "(I)V".equals(expression.getSignature())) {
                                    matches[0]++;
                                    expression.replace("{ $_ = new java.net.InetSocketAddress(\"" + ip + "\", $1); }");
                                }
                            }
                        });
                        if (matches[0] != 1) throw new IllegalStateException("Expected one address construction, found " + matches[0]);
                        byte[] result = type.toBytecode();
                        patched = true;
                        log("HA constructor patched; requested address=" + ip + ":" + port);
                        return result;
                    } catch (Throwable failure) {
                        fatal("HA bytecode transformation failed", failure);
                        return null; // halt never returns
                    } finally {
                        if (type != null) type.detach();
                    }
                }
            });
            Thread checker = new Thread(() -> {
                try {
                    long deadline = System.nanoTime() + timeout * 1_000_000_000L;
                    while (System.nanoTime() < deadline) {
                        List<String> listeners = listeners(port);
                        if (!listeners.isEmpty()) {
                            String expected = ipv4Hex(address.getAddress());
                            for (String listener : listeners) {
                                if (!listener.equals(expected)) {
                                    throw new IllegalStateException("Unexpected listening address (proc hex): " + listener);
                                }
                            }
                            if (!patched) throw new IllegalStateException("Listener exists but target was not patched");
                            log("PASS: this JVM listens exclusively on " + ip + ":" + port);
                            return;
                        }
                        Thread.sleep(500);
                    }
                    throw new IllegalStateException("Startup check timed out; patched=" + patched);
                } catch (Throwable failure) {
                    fatal("HA listener verification failed", failure);
                }
            }, "rocketmq-ha-bind-check");
            checker.setDaemon(true);
            checker.start();
            log("Installed; listener verification timeout=" + timeout + "s");
        } catch (Throwable failure) {
            fatal("Agent initialization failed", failure);
        }
    }

    private static List<String> listeners(int port) throws Exception {
        Set<String> sockets = new HashSet<>();
        try (DirectoryStream<Path> descriptors = Files.newDirectoryStream(Paths.get("/proc/self/fd"))) {
            for (Path descriptor : descriptors) {
                try {
                    String link = Files.readSymbolicLink(descriptor).toString();
                    if (link.startsWith("socket:[")) sockets.add(link.substring(8, link.length() - 1));
                } catch (NoSuchFileException ignored) { /* Descriptor closed during scan. */ }
            }
        }
        List<String> result = new ArrayList<>();
        for (String table : Arrays.asList("/proc/self/net/tcp", "/proc/self/net/tcp6")) {
            Path path = Paths.get(table);
            if (!Files.exists(path) && table.endsWith("tcp6")) continue;
            for (String line : Files.readAllLines(path, StandardCharsets.US_ASCII)) {
                String[] fields = line.trim().split("\\s+");
                if (fields.length < 10 || !"0A".equals(fields[3]) || !sockets.contains(fields[9])) continue;
                String[] local = fields[1].split(":");
                if (Integer.parseInt(local[1], 16) == port) result.add(local[0].toUpperCase(Locale.ROOT));
            }
        }
        return result;
    }

    private static String ipv4Hex(byte[] bytes) {
        StringBuilder result = new StringBuilder();
        // Linux /proc prints IPv4 words in host byte order (including aarch64 LE).
        boolean little = java.nio.ByteOrder.nativeOrder() == java.nio.ByteOrder.LITTLE_ENDIAN;
        for (int i = 0; i < 4; i++) result.append(String.format(Locale.ROOT, "%02X", bytes[little ? 3 - i : i] & 255));
        return result.toString();
    }

    private static void log(String message) { System.err.println("[ha-bind-agent] " + message); }
    private static void fatal(String message, Throwable failure) {
        try { log("FATAL: " + message); failure.printStackTrace(System.err); System.err.flush(); }
        finally { Runtime.getRuntime().halt(78); }
    }
}
