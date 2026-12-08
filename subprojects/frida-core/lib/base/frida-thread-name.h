#ifndef __FRIDA_THREAD_NAME_H__
#define __FRIDA_THREAD_NAME_H__

#include <glib.h>

/*
 * 线程名伪装的唯一规则来源，Vala 侧的等价实现见 lib/base/thread-name.vala。
 *
 * 目的：让 Frida 创建的线程在 ps -T 以及 /proc/self/task/<tid>/status 的 Name
 * 字段里，与 JVM 线程池线程不可区分。历史名称（gmain、gdbus、gum-js-loop、
 * frida-* 等）会被部分反调试模块按名字直接命中并终止进程。
 *
 * 命名格式固定为 pool-<业务号>-thread-<随机号>：
 *   - 业务号取 1-9，用于区分线程用途，排查问题时不至于完全失去线索；
 *   - 随机号取 1-9，模拟线程池内的工作线程序号，每次创建时随机取值。
 *
 * 注意长度：完整名称恒为 15 字节，正好容得进 GLib 内部的 char name[16]
 * （见 gthreadprivate.h）与 Linux 的 TASK_COMM_LEN(16)，不会被截断。
 */
typedef enum {
  FRIDA_THREAD_NAME_MAIN_LOOP = 1,        /* Core / Server / Helper 主循环 */
  FRIDA_THREAD_NAME_AGENT = 2,            /* Agent 运行时线程 */
  FRIDA_THREAD_NAME_GADGET = 3,           /* Gadget 控制服务工作线程 */
  FRIDA_THREAD_NAME_SCRIPT_SCHEDULER = 4, /* Gum JS 脚本调度线程 */
  FRIDA_THREAD_NAME_GLIB = 5,             /* GLib / GIO 基础设施线程 */
  FRIDA_THREAD_NAME_HOST_BACKEND = 6,     /* 主机侧设备 / Helper 接入线程 */
  FRIDA_THREAD_NAME_P2P = 7,              /* P2P 证书生成等辅助线程 */
  FRIDA_THREAD_NAME_NATIVE_BACKEND = 8,   /* Prospero / 内核等原生后端线程 */
  FRIDA_THREAD_NAME_GUM = 9,              /* Gum 进程与线程内部辅助线程 */
} FridaThreadNameBusiness;

/* 生成 pool-<business>-thread-<worker> 形式的名称，调用方负责 g_free()。 */
static inline gchar *
frida_thread_name_pool (guint business,
                        guint worker)
{
  return g_strdup_printf ("pool-%u-thread-%u", business, worker);
}

/* 生成 pool-<business>-thread-<随机 1-9> 形式的名称，调用方负责 g_free()。 */
static inline gchar *
frida_thread_name_random (guint business)
{
  return frida_thread_name_pool (business, (guint) g_random_int_range (1, 10));
}

#endif
