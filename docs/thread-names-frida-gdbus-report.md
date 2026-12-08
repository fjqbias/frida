# Frida / GDBus 线程名称源码排查报告

## 1. 范围与结论

- 排查日期：2026-12-08。
- 项目目录：`D:\BIGAI\frida`；当前分支：`anti_frida`。
- 当前 HEAD：`bbba3e5490b42b7c7f024c61401a65cdf88e578d`。
- 范围：本地已存在的 Frida Core、Gum、内嵌 GLib/GIO 源码，以及 Barebone 和平台专用线程入口。生产代码与测试代码分开记录。
- 方法：静态检索命名字符串、线程创建 API、命名常量及其调用点，并阅读上下文。包含默认搜索可能遗漏的隐藏或忽略路径；没有构建、运行或采集目标进程线程。

**结论：项目确实存在包含 `frida` 的线程创建名称，也存在直接创建名为 `gdbus` 的线程的代码。** 两者并非同一层：`frida-*` 多由 Frida 业务代码指定，`gdbus` 来自本地 GLib/GIO 的共享 D-Bus I/O 线程。

另有三个重要区别：

1. 当前源码中，Gadget 工作线程的初始名称是 `worker`，Gum JS 调度线程是 `js`。
2. `frida-gadget-tcp-%u` 和 `frida-gadget-unix` 是后续改名，不是新建线程；改名实现目前只在 Darwin 生效。
3. 本地 GLib 创建线程时只保存 15 字节名称正文，因此源码完整名称不一定等于系统最终显示的名称。

## 2. Frida 业务代码中的创建名称

以下名称均直接作为 `g_thread_new()` 或 Vala `new Thread<T>()` 的名称参数。

| 源码名称 | 创建位置 | 所在功能 / 触发条件 |
| --- | --- | --- |
| `frida-main-loop` | [frida-glue.c:63](/D:/BIGAI/frida/subprojects/frida-core/src/frida-glue.c:63) | `frida_init_with_runtime()` 在 `FRIDA_RUNTIME_OTHER` 模式启动 Core 主循环；`FRIDA_RUNTIME_GLIB` 不走这个创建分支。 |
| `frida-eternal-agent` | [agent.vala:385](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:385) | `keep_running_eternalized()` 创建运行 Agent 主循环的线程。 |
| `frida-eternal-agent` | [agent.vala:581](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:581) | `recreate_agent_thread_after_fork()` 的 `controller == null` 分支，线程执行 `run_after_transition()`。 |
| `frida-eternal-agent` | [agent.vala:689](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:689) | `recreate_agent_thread_after_specialization()` 的无 `specialized_pipe_address` 分支，线程执行 `run_after_transition()`。 |
| `frida-agent-emulated` | [agent.vala:1451](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:1451) | Android NativeBridge / 仿真 Agent 路径，入口为 `run_emulated_agent`。 |
| `frida-agent-container` | [agent-container.vala:106](/D:/BIGAI/frida/subprojects/frida-core/src/agent-container.vala:106) | `start_worker_thread()` 启动容器工作线程；`run()` 内调用 Agent 的 `main_impl()`。 |
| `frida-generate-certificate` | [p2p.vala:892](/D:/BIGAI/frida/subprojects/frida-core/lib/base/p2p.vala:892) | `generate_certificate()` 异步生成证书，完成后回到调用方主上下文；文件受 `HAVE_NICE` 条件控制。 |
| `frida-server-main-loop` | [server.vala:181](/D:/BIGAI/frida/subprojects/frida-core/server/server.vala:181) | **仅 `DARWIN` 分支**创建工作线程执行 `run_application()`；其他平台在当前线程执行它。 |
| `frida-helper-main-loop` | [frida-helper-service.vala:8](/D:/BIGAI/frida/subprojects/frida-core/src/darwin/frida-helper-service.vala:8) | Darwin Helper 服务工作线程，执行 `DarwinHelperService.run()`。 |
| `frida-helper-factory` | [frida-helper-process.vala:162](/D:/BIGAI/frida/subprojects/frida-core/src/windows/frida-helper-process.vala:162) | Windows Helper 的 `obtain()` 首次发起获取请求时，启动 `obtain_worker()`。 |
| `frida-core-device-usb` | [device-monitor-portable.vala:161](/D:/BIGAI/frida/subprojects/frida-core/src/fruity/device-monitor-portable.vala:161) | `PortableCoreDeviceBackend.start()` 启动 USB 工作线程，入口为 `perform_usb_work`。 |
| `frida-android-helper` | [linux-host-session.vala:560](/D:/BIGAI/frida/subprojects/frida-core/src/linux/linux-host-session.vala:560) | **`ANDROID` 条件内**，`AndroidHelperService` 构造时创建，使用独立 `MainContext` / `MainLoop`。 |
| `frida-app-launch` | [binjector.vala:679](/D:/BIGAI/frida/subprojects/frida-core/src/prospero/binjector.vala:679) | Prospero 平台 `AppLauncher.launch()` 创建执行 `request.run` 的线程。 |

这些位置不表示所有线程会在同一个进程、平台或会话中同时存在。例如 Server/Helper 的工作线程不能直接等同于被加载 Agent 所在进程的线程。

## 3. 常量传名及内核线程

只搜索 `g_thread_new()` 会遗漏以下路径。

| 名称 | 创建 / 使用位置 | 说明 |
| --- | --- | --- |
| `frida-agent` | [binjector.vala:407](/D:/BIGAI/frida/subprojects/frida-core/src/prospero/binjector.vala:407) | Prospero 的 `start_agent_thread()` 将名称常量写入参数存储，并作为 `scePthreadCreate` 的名称参数传入。 |
| `frida-agent` | [frida-kmod.c:666](/D:/BIGAI/frida/subprojects/frida-core/src/barebone/agent/linux/frida-kmod.c:666) | Barebone/Linux 模块的 `frida_kmod_spawn_thread()` 使用 `kthread_run()` 创建内核线程。 |
| `frida-op` | [frida-kmod.c:1185](/D:/BIGAI/frida/subprojects/frida-core/src/barebone/agent/linux/frida-kmod.c:1185) | 同一模块的 `frida_kmod_install_hooks()` 创建入口为 `frida_op_worker_fn` 的内核工作线程。 |
| `frida` | [native.rs:200](/D:/BIGAI/frida/subprojects/frida-core/src/barebone/agent/src/linux/native.rs:200) | Barebone/Linux 原生实现的 `spawn_thread()` 将 `c"frida"` 传给 `_kthread_create_on_node()`，随后唤醒线程。 |

Prospero 名称常量定义在 [binjector.vala:1450](/D:/BIGAI/frida/subprojects/frida-core/src/prospero/binjector.vala:1450)：

```vala
private const string AGENT_THREAD_NAME = "frida-agent";
```

上述 Barebone/Linux 是内核侧专用路径，不能视为普通 Android 用户态 Agent 必然创建的线程。

## 4. `gdbus` 的准确来源与调用链

### 4.1 创建位置

本地创建点位于 [gdbusprivate.c:307](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/gio/gdbusprivate.c:307)，函数为 `gdbus_shared_thread_start()`：

```c
data->thread = g_thread_new ("gdbus",
                             gdbus_shared_thread_func,
                             data);
```

线程入口 [gdbus_shared_thread_func():287](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/gio/gdbusprivate.c:287) 设置私有线程默认上下文并运行 `GMainLoop`。这是 GDBus 连接共享的后台 I/O 线程，不是每个连接各建一个线程。

### 4.2 从 Frida 到 GLib/GIO

```text
Frida 创建 GLib.DBusConnection
  -> GDBusConnection 初始化
  -> _g_dbus_worker_new()
  -> _g_dbus_shared_thread_ref()
  -> 首次引用时创建 SharedThreadData / context / loop
  -> gdbus_shared_thread_start()
  -> g_thread_new("gdbus", gdbus_shared_thread_func, data)
```

关键证据：

| 层级 | 位置 | 行为 |
| --- | --- | --- |
| Agent | [agent.vala:1217](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:1217) | `setup_connection_with_stream()` 创建 `DBusConnection`，用于 Agent 通信。 |
| Gadget | [gadget.vala:1483](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget.vala:1483) | 控制服务连接路径创建 `DBusConnection`。 |
| GIO 连接 | [gdbusconnection.c:2969](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/gio/gdbusconnection.c:2969) | 初始化连接时调用 `_g_dbus_worker_new()`。 |
| GIO Worker | [gdbusprivate.c:1825](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/gio/gdbusprivate.c:1825) | 获取共享线程数据：`_g_dbus_shared_thread_ref()`。 |
| 共享初始化 | [gdbusprivate.c:339](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/gio/gdbusprivate.c:339) | 仅当共享数据为空时分配上下文和循环，并启动线程。 |
| 停止 | [gdbusprivate.c:317](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/gio/gdbusprivate.c:317) | 向共享上下文投递退出回调，再 `g_thread_join()`。 |

这里的 D-Bus 连接可直接基于 `IOStream`，不要求连接系统 D-Bus 总线。`gdbus` 也不是 Frida 专属线程名，其他使用 GIO D-Bus 的程序同样可能创建它。

### 4.3 依赖来源

[Core 的 glib.wrap](/D:/BIGAI/frida/subprojects/frida-core/subprojects/glib.wrap:1) 与 [Gum 的 glib.wrap](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib.wrap:1) 都声明使用 `https://github.com/frida/glib.git`，revision 为 `ae4ec44f4484bf22ff387e712c5e9902af07c0c7`。

本文引用的是**当前工作区实际存在的 GLib 源码**。Wrap 中的 revision 是依赖声明，不能代替对本地文件内容的检查，也不能证明本地产物已经使用了这些文件。

## 5. Gadget 的初始名称与 Darwin 改名

创建点为 [gadget-glue.c:115](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget-glue.c:115)：

```c
worker_thread = g_thread_new ("worker", run_worker_loop, NULL);
```

`run_worker_loop()` 运行 Gadget 的工作循环。`start()` 将启动任务投递到该上下文，`perform_start()` 在控制服务启动后根据监听地址尝试修改当前线程名称：

| 名称 / 模板 | 调用位置 | 条件 |
| --- | --- | --- |
| `frida-gadget-tcp-%u` | [gadget.vala:583](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget.vala:583) | 控制服务监听地址是 `InetSocketAddress`，`%u` 为实际监听端口。 |
| `frida-gadget-unix` | [gadget.vala:594](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget.vala:594) | 非 Windows 的 UNIX socket 监听分支。 |

平台实现必须一起看：

- [gadget-darwin.m:65](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget-darwin.m:65)：调用 `pthread_setname_np(name)`，实际执行改名。
- [gadget-glue.c:204](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget-glue.c:204)：非 Darwin 实现为空函数，注释明确目前只在 i/macOS 实现。

因此不能仅根据 Vala 的改名调用，断言 Android/Linux Gadget 会出现 `frida-gadget-tcp-*` 或 `frida-gadget-unix`。

## 6. 相关但不含 `frida` / `gdbus` 的名称

| 当前源码名称 | 位置 | 说明 |
| --- | --- | --- |
| `worker` | [gadget-glue.c:115](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget-glue.c:115) | Gadget 初始工作线程名称。 |
| `js` | [gumscriptscheduler.c:117](/D:/BIGAI/frida/subprojects/frida-gum/bindings/gumjs/gumscriptscheduler.c:117) | JS 调度线程；启用后台线程且尚未创建时启动，入口为 `gum_script_scheduler_run_js_loop`。 |
| `glib-worker` | [gmain.c:7408](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gmain.c:7408) | 当前 GLib 内部工作循环线程，入口为 `glib_worker_main`。 |
| `pool-%d` | [gthreadpool.c:308](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadpool.c:308)、[gthreadpool.c:484](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadpool.c:484) | GLib 线程池工作线程的动态名称。 |
| `pool-spawner` | [gthreadpool.c:1482](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadpool.c:1482) | GLib 线程池创建辅助线程。 |
| `gum-modify-thread-worker` | [gumprocess-linux.c:740](/D:/BIGAI/frida/subprojects/frida-gum/gum/backend-linux/gumprocess-linux.c:740) | Linux Gum 修改当前线程状态的特定分支创建的辅助线程。 |

本地已检索的线程创建和命名实现中，没有找到 `gum-js-loop` 或字符串线程名 `gmain` 的创建点。不能将其他版本的名称直接套到当前工作区。

## 7. 名称如何落到操作系统

对当前本地 GLib 的普通用户态创建路径：

```text
g_thread_new(name, func, data)
  -> g_thread_new_internal()
  -> g_system_thread_new()
  -> g_thread_proxy()
  -> g_system_thread_set_name()
  -> 业务线程入口 func(data)
```

命名发生在新线程入口代理中，并非创建 API 返回后就一定已完成。证据见 [gthread.c:1102](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthread.c:1102)。

### 7.1 本地 GLib 的 15 字节限制

- [gthreadprivate.h:40](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadprivate.h:40) 将内部名称保存为 `char name[16]`。
- [gthread-posix.c:845](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthread-posix.c:845) 用 `g_strlcpy()` 复制到此缓冲区。
- [gthread-win32.c:527](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthread-win32.c:527) 同样最多复制 15 字节正文。

所以这不只是 Linux 内核名称长度问题：**本地这份 GLib 的 POSIX 和 Windows 创建路径，本身已先截短名称**。以下为 ASCII 名称通过上述路径后的预期值，不是实测记录：

| 源码完整名称 | 15 字节截短值 |
| --- | --- |
| `frida-eternal-agent` | `frida-eternal-a` |
| `frida-agent-emulated` | `frida-agent-emu` |
| `frida-agent-container` | `frida-agent-con` |
| `frida-android-helper` | `frida-android-h` |
| `frida-generate-certificate` | `frida-generate-` |
| `gdbus` | `gdbus` |

系统调用层见 [gthread-posix.c:925](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthread-posix.c:925)：Darwin 使用单参数 `pthread_setname_np()`，Linux 等使用带线程参数的版本；实际支持由编译条件决定。Windows 见 [gthread-win32.c:709](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthread-win32.c:709)，优先使用 `SetThreadDescription`，失败后走异常式命名。

Gadget 的 Darwin 后续改名直接调用平台 API，不经过上述 GLib 创建名称缓冲区；Barebone 内核线程与 Prospero 原生创建同样不应套用这一 GLib 路径。

## 8. 测试代码及排除项

- [test-agent.vala:490](/D:/BIGAI/frida/subprojects/frida-core/tests/test-agent.vala:490) 创建 `frida-test-agent-worker`，入口为 `agent_main_worker`。这是测试线程，不作为生产运行必然存在的线程。
- [loader.c:64](/D:/BIGAI/frida/subprojects/frida-core/src/linux/helpers/loader.c:64) 使用 `pthread_create()` 启动 `frida_main`，但该调用没有名称参数；函数名包含 `frida` 不等于操作系统线程名包含 `frida`。
- Barebone 的 [gthread.rs:543](/D:/BIGAI/frida/subprojects/frida-core/src/barebone/agent/src/gthread.rs:543) 自定义线程创建桥接将名称参数声明为 `_name`，没有使用它，而是交由平台 `spawn_thread()`。不能假设普通 GLib 的名称传播规则适用于此路径。
- `native.rs` 中另有 `c"frida"` 用于等待队列及 IRQ 注册；这些参数不是本文已确认的线程创建名称，不计入线程名清单。
- `DBusConnection`、`GDBusProxy` 类型名、`gdbus` 工具目录、GMainContext/GMainLoop 变量名、文件名及临时路径，不自动视为线程名。

## 9. 复查方式与限制

在项目根目录执行以下只读搜索，可覆盖本文主要入口：

```powershell
rg -n --hidden --no-ignore 'g_thread_(new|try_new)|new Thread[<(]|set_thread_name|pthread_setname_np|kthread_run|_kthread_create_on_node|AGENT_THREAD_NAME' subprojects --glob '!**/.git/**' --glob '!**/tests/**'
rg -n --hidden --no-ignore 'gdbus_shared_thread_start|_g_dbus_worker_new|_g_dbus_shared_thread_ref' subprojects/frida-gum/subprojects/glib/gio
```

本报告只证明相应代码和名称存在，以及静态可见的触发条件，不证明某次运行已经创建这些线程，也不证明系统命名调用一定成功。未初始化的语言绑定子模块、未下载的外部依赖和构建产物不在本次验证范围内。线程名称也可能被后续代码修改，不能单独作为组件身份判定依据。

本次改造前，仓库仅把 `gum-js-loop`、`frida-gadget`、`gmain` 三个名字改掉；改造范围与映射见第 10 节。

## 10. 线程名伪装改造记录（2026-12-08）

### 10.1 规则

所有 Frida 自己创建的线程统一改为 `pool-<业务号>-thread-<随机号>`，模仿
`java.util.concurrent.ThreadPoolExecutor` 的默认线程命名：

- 业务号固定取 1-9，用它区分"这个线程是干什么的"，排查时还能对上号；
- 序号在 1-9 之间，创建线程时从一张预生成的序号池里取，取法见 10.7；
- 完整名称恒为 15 字节，正好等于 GLib `char name[16]`（见第 7.1 节）与 Linux
  `TASK_COMM_LEN` 的上限减一，所以 `ps -T`/`/proc/self/task/*/status` 里看到的就是
  完整名字，不存在"源码里写得长、实际被截短"的偏差。

规则与序号池共有三份实现，分别落在三个互不依赖的库里：

- frida-core：[frida-thread-name.h](/D:/BIGAI/frida/subprojects/frida-core/lib/base/frida-thread-name.h)
  提供业务号枚举、序号池与 `frida_thread_name_random()` / `frida_thread_name_pool()`；
  Vala 侧 [thread-name.vala](/D:/BIGAI/frida/subprojects/frida-core/lib/base/thread-name.vala)
  的 `Frida.ThreadNames` 直接绑定这两个 C 函数（`cheader_filename`），不重复实现；
- frida-gum：[gumthreadname.h](/D:/BIGAI/frida/subprojects/frida-gum/gum/gumthreadname.h)，
  提供 `gum_thread_name_random_new()`；
- 内嵌 GLib：[gthreadname.h](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadname.h)，
  提供 `_g_thread_name_random()`。

内核模块、Rust barebone 与 Prospero 需要编译期常量，因此使用固定序号。

### 10.2 业务号分配

| 业务号 | 归属 |
| --- | --- |
| 1 | Core / Server / Darwin Helper 的主循环线程 |
| 2 | Agent 运行时（eternal agent、NativeBridge 仿真、AgentContainer） |
| 3 | Gadget 控制服务工作线程 |
| 4 | Gum JS 脚本调度线程 |
| 5 | GLib / GIO 基础设施线程（GDBus、GLib worker、线程池） |
| 6 | 主机侧接入线程（Android Helper、USB、Windows Helper、QNX pulse reader） |
| 7 | P2P 证书生成 |
| 8 | 原生后端（Prospero、Linux 内核模块、Rust barebone） |
| 9 | Gum 进程/线程内部辅助线程 |

### 10.3 改名映射

`<r>` 表示创建时随机取 1-9。

| 原线程名 | 新线程名 | 位置 |
| --- | --- | --- |
| `frida-main-loop` | `pool-1-thread-<r>` | [frida-glue.c:67](/D:/BIGAI/frida/subprojects/frida-core/src/frida-glue.c:67) |
| `frida-server-main-loop` | `pool-1-thread-<r>` | [server.vala:181](/D:/BIGAI/frida/subprojects/frida-core/server/server.vala:181) |
| `frida-helper-main-loop` | `pool-1-thread-<r>` | [frida-helper-service.vala:8](/D:/BIGAI/frida/subprojects/frida-core/src/darwin/frida-helper-service.vala:8) |
| `frida-eternal-agent`（3 处） | `pool-2-thread-<r>` | [agent.vala:385](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:385)、[581](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:581)、[689](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:689) |
| `frida-agent-emulated` | `pool-2-thread-<r>` | [agent.vala:1451](/D:/BIGAI/frida/subprojects/frida-core/lib/agent/agent.vala:1451) |
| `frida-agent-container` | `pool-2-thread-<r>` | [agent-container.vala:106](/D:/BIGAI/frida/subprojects/frida-core/src/agent-container.vala:106) |
| `worker`（Gadget 创建名） | `pool-3-thread-<r>` | [gadget-glue.c:120](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget-glue.c:120) |
| `frida-gadget-tcp-%u` | `pool-3-thread-<监听端口>`（见 10.4） | [gadget.vala:589](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget.vala:589) |
| `frida-gadget-unix` | `pool-3-thread-<r>` | [gadget.vala:600](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget.vala:600) |
| `js`（历史名 `gum-js-loop`） | `pool-4-thread-<r>` | [gumscriptscheduler.c:123](/D:/BIGAI/frida/subprojects/frida-gum/bindings/gumjs/gumscriptscheduler.c:123) |
| `gdbus` | `pool-5-thread-<r>` | [gdbusprivate.c:317](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/gio/gdbusprivate.c:317) |
| `glib-worker`（历史名 `gmain`） | `pool-5-thread-<r>` | [gmain.c:7412](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gmain.c:7412) |
| `pool-%d` | `pool-5-thread-<1-9 循环>` | [gthreadpool.c:309](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadpool.c:309)、[486](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadpool.c:486) |
| `pool-spawner` | `pool-5-thread-<r>` | [gthreadpool.c:1488](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadpool.c:1488) |
| `frida-android-helper` | `pool-6-thread-<r>` | [linux-host-session.vala:560](/D:/BIGAI/frida/subprojects/frida-core/src/linux/linux-host-session.vala:560) |
| `frida-core-device-usb` | `pool-6-thread-<r>` | [device-monitor-portable.vala:161](/D:/BIGAI/frida/subprojects/frida-core/src/fruity/device-monitor-portable.vala:161) |
| `frida-helper-factory` | `pool-6-thread-<r>` | [frida-helper-process.vala:162](/D:/BIGAI/frida/subprojects/frida-core/src/windows/frida-helper-process.vala:162) |
| `pulse-reader` | `pool-6-thread-<r>` | [qinjector.vala:247](/D:/BIGAI/frida/subprojects/frida-core/src/qnx/qinjector.vala:247) |
| `frida-generate-certificate` | `pool-7-thread-<r>` | [p2p.vala:892](/D:/BIGAI/frida/subprojects/frida-core/lib/base/p2p.vala:892) |
| `frida-app-launch` | `pool-8-thread-<r>` | [binjector.vala:679](/D:/BIGAI/frida/subprojects/frida-core/src/prospero/binjector.vala:679) |
| `frida-agent`（Prospero 常量） | `pool-8-thread-3` | [binjector.vala:1451](/D:/BIGAI/frida/subprojects/frida-core/src/prospero/binjector.vala:1451) |
| `frida-agent`（内核模块） | `pool-8-thread-1` | [frida-kmod.c:667](/D:/BIGAI/frida/subprojects/frida-core/src/barebone/agent/linux/frida-kmod.c:667) |
| `frida-op`（内核模块） | `pool-8-thread-2` | [frida-kmod.c:1186](/D:/BIGAI/frida/subprojects/frida-core/src/barebone/agent/linux/frida-kmod.c:1186) |
| `frida`（Rust `_kthread_create_on_node`） | `pool-8-thread-4` | [native.rs:205](/D:/BIGAI/frida/subprojects/frida-core/src/barebone/agent/src/linux/native.rs:205) |
| `gum-modify-thread-worker` | `pool-9-thread-<r>` | [gumprocess-linux.c:743](/D:/BIGAI/frida/subprojects/frida-gum/gum/backend-linux/gumprocess-linux.c:743) |

内核线程名（`pool-8-thread-1/2`）与 Rust 静态名（`pool-8-thread-4`）无法在运行时随机，
因此固定随机号；它们仍满足 15 字节上限，`comm` 不会截断。

### 10.4 唯一例外：Gadget 的 TCP 监听线程名

`Fruity.Injector` 通过枚举目标进程线程名来发现"已经加载过的 Gadget"并取出它的监听端口
（见 [injector.vala:133](/D:/BIGAI/frida/subprojects/frida-core/src/fruity/injector.vala:133)
的 `setup()`）。这条线程名是跨进程的唯一握手通道，所以：

- 名称改成 `pool-3-thread-<监听端口>`，形如 `pool-3-thread-27043`，业务号仍固定为 3，
  池内序号位置换成端口号；
- 识别正则同步改为
  [/^pool-3-thread-(\d{2,5})$/](/D:/BIGAI/frida/subprojects/frida-core/src/fruity/injector.vala:149)，
  要求序号至少两位，避免把 Gadget 刚创建、还没开始监听时的随机序号（1-9，只有一位）
  误判成端口；
- 该改名只在 Darwin 生效（[gadget-darwin.m:68](/D:/BIGAI/frida/subprojects/frida-core/lib/gadget/gadget-darwin.m:68)
  调用 `pthread_setname_np`，上限 63 字节），所以 19 字节的端口型名称不会被截断；
- Android / Linux 上 `frida_gadget_environment_set_thread_name()` 仍是空实现，Gadget 线程
  保持创建时的 `pool-3-thread-<r>`。

如果以后要求这个位置也必须严格是 1-9，需要把端口改走别的通道（例如 Gadget 导出一个全局变量，
由 Injector 通过 LLDB 读内存），本次没有为此引入额外机制。

### 10.5 没有改的部分

- 测试代码里的线程名（`frida-test-agent-worker`、`thread-suspend-worker`、`input-worker`）
  只在 Frida 自身测试运行时出现，不进入目标进程，保持原样。
- [loader.c:64](/D:/BIGAI/frida/subprojects/frida-core/src/linux/helpers/loader.c:64) 的
  `pthread_create()` 本来就不带名称参数，无需处理。
- 线程名不参与任何身份判断：除上面 `Fruity.Injector` 的端口发现外，仓库里没有按名字
  查找线程的逻辑，`ThreadListCloaker`、`ThreadSuspendMonitor` 都按 tid 工作。

### 10.6 自查方式

```powershell
rg -n 'ThreadNames\.(random|pool)|frida_thread_name_(random|pool)' subprojects --glob '!**/tests/**'
rg -n '"frida-(main|eternal|agent|server|helper|gadget|core|app|generate|op)|"gdbus"|"gmain"|"gum-js-loop"' subprojects --glob '!**/tests/**' --glob '!**/compat/**'
```

构建后可在目标进程验证（名称应全部是 `pool-<1-9>-thread-<1-9>`）：

```bash
adb shell 'for t in /proc/<pid>/task/*; do cat $t/comm; done' | sort -u
```

### 10.7 序号池与 fork 安全

线程名最初用 `g_random_int_range()` 取序号，这条路在 fork 出来的子进程里不安全：
它内部要拿 GLib 的 `global_random` 锁（见 [grand.c:643](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/grand.c:643)），
而线程命名恰好发生在子进程里 —— Gadget 在 zygote 子进程里初始化，Agent 在 fork 之后
重建线程。子进程只会继承 fork 那一刻的锁状态，持有锁的线程并不存在，取数于是永久阻塞。

现在改成预生成序号池，三份实现（core / Gum / GLib）逻辑一致：

1. 池在首次使用时填充 100 个 1-9 的序号，**填充完成后只读**；
2. 取数用**原子自增索引**，路径上不取任何锁；
3. 索引**耗尽后回绕到 0 复用同一批序号**，不重新生成，所以不存在"补货时又要同步"的分支；
4. 填充种子只取本进程内的地址（静态数组地址、栈地址）加一个原子计数，不读时钟、
   不读环境变量、不进临界区，因此填充本身也不会被 fork 打断成死锁。

取数函数的形状（以 GLib 版为例）：

```c
static inline guint
_g_thread_name_next_worker (void)
{
  guint index;

  if (G_UNLIKELY (!g_atomic_int_get (&g_thread_name_workers_ready)))
    _g_thread_name_fill_workers ();

  /* 原子自增，回绕后（含溢出成负数）取模即可继续复用 */
  index = (guint) g_atomic_int_add (&g_thread_name_workers_index, 1) % G_THREAD_NAME_POOL_SIZE;

  return g_thread_name_workers[index];
}
```

三处实现与调用点：

| 库 | 序号池 | 调用点 |
| --- | --- | --- |
| frida-core | [frida-thread-name.h](/D:/BIGAI/frida/subprojects/frida-core/lib/base/frida-thread-name.h) `frida_thread_name_random()` | `frida-glue.c`、`gadget-glue.c`，Vala 侧经 `ThreadNames.random()` 绑定 |
| frida-gum | [gumthreadname.h](/D:/BIGAI/frida/subprojects/frida-gum/gum/gumthreadname.h) `gum_thread_name_random_new()` | `gumscriptscheduler.c`、`gumprocess-linux.c` |
| 内嵌 GLib | [gthreadname.h](/D:/BIGAI/frida/subprojects/frida-gum/subprojects/glib/glib/gthreadname.h) `_g_thread_name_random()` | `gdbusprivate.c`、`gmain.c`、`gthreadpool.c` |

Vala 侧不再调用 `GLib.Random.int_range()`，`ThreadNames.random()` / `ThreadNames.pool()`
直接绑定上面两个 C 函数（`[CCode (cname=..., cheader_filename=...)]`），格式只有 C 侧一份。

之前为绕开随机数锁而加的 GLib 改动（`_g_random_prepare_to_fork()` /
`_g_random_recover_from_fork()` 以及 `glib/tests/rand.c` 里的 fork 用例）已随本次改造撤掉，
因为调用点已经不再走全局随机数。需要恢复时：

```powershell
git checkout 776ccb1 -- subprojects/frida-gum/subprojects/glib/glib/glib-fork.c `
                     subprojects/frida-gum/subprojects/glib/glib/glib-fork.h `
                     subprojects/frida-gum/subprojects/glib/glib/grand.c `
                     subprojects/frida-gum/subprojects/glib/glib/tests/rand.c
```

校验方式：

- 三个头文件用 `gcc -std=c99 -Wall -Wextra -fsyntax-only` 配桩头文件单独编译通过；
- 改完的 C 文件与 HEAD 版本括号配对一致、`git diff --check` 干净；
- 完整构建与 fork 回归仍需在 CI 上跑（本机没有 Vala/Meson 工具链）。
