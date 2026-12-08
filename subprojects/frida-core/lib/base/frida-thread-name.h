#ifndef __FRIDA_THREAD_NAME_H__
#define __FRIDA_THREAD_NAME_H__

#include <glib.h>

/*
 * 线程名格式：pool-<业务号>-thread-<序号>
 *   - 业务号取 1-9，标注这个线程是做什么的；
 *   - 序号在创建线程时从下面这张 1-9 的序号池里取。
 *
 * 序号池的设计约束（Gum 与内嵌 GLib 中有等价实现）：
 *   - 池在首次使用时填充一次，填充完成后只读；
 *   - 取数用原子自增索引，路径上不取任何锁；
 *   - 索引耗尽后回绕到 0，复用同一批序号，不重新生成。
 *
 * 为什么不用 g_random_int_range()：它要抢 GLib 的全局随机数锁，而线程命名会发生在
 * fork 出来的子进程里（子进程加载 Gadget、Agent 在 fork 之后重建线程）。子进程可能
 * 继承一把被其他线程持有、却已经没有任何线程能释放的锁，取数就会永久阻塞。预生成
 * 池把"生成随机数"提前到一次无需同步的计算里，取数就只是读数组加一次原子自增。
 *
 * 名称长度：完整名称恒为 15 字节，正好容得进 GLib 内部的 char name[16]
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

#define FRIDA_THREAD_NAME_POOL_SIZE 100

/*
 * 序号池状态。static 表示每个编译单元各持有一份，互不干扰；填充完成后只读，
 * 因此 fork 后子进程里读这张表不需要任何同步。
 */
static guint8 frida_thread_name_workers[FRIDA_THREAD_NAME_POOL_SIZE];
static gint frida_thread_name_workers_ready = FALSE;
static gint frida_thread_name_workers_index = 0;
static gint frida_thread_name_workers_seqno = 0;

static inline void
frida_thread_name_fill_workers (void)
{
  guint64 state;
  guint i;

  /*
   * 种子只取本进程内的地址，不读时钟、不读环境变量、不进临界区：
   * 池是静态数组，地址由 ASLR 决定；再混入一个原子计数，让同一编译单元内
   * 的重复填充也能得到不同的一批数。
   */
  state = (guint64) GPOINTER_TO_SIZE (frida_thread_name_workers);
  state ^= (guint64) GPOINTER_TO_SIZE (&state) << 20;
  state ^= ((guint64) (guint) g_atomic_int_add (&frida_thread_name_workers_seqno, 1)) << 40;
  if (state == 0)
    state = G_GUINT64_CONSTANT (0x9e3779b97f4a7c15);

  for (i = 0; i < FRIDA_THREAD_NAME_POOL_SIZE; i++)
  {
    /* xorshift64：只有移位和异或，不分配、不加锁 */
    state ^= state << 13;
    state ^= state >> 7;
    state ^= state << 17;
    frida_thread_name_workers[i] = (guint8) (1 + state % 9);
  }

  /* 整批写完才置位，读取方看到 ready 时表里已经全是 1-9 的完整值 */
  g_atomic_int_set (&frida_thread_name_workers_ready, TRUE);
}

/* 取下一个序号（1-9）。首次并发调用可能重复填充一次，写入的仍是合法值。 */
static inline guint
frida_thread_name_next_worker (void)
{
  guint index;

  if (G_UNLIKELY (!g_atomic_int_get (&frida_thread_name_workers_ready)))
    frida_thread_name_fill_workers ();

  /* 原子自增，回绕后（含溢出成负数）取模即可继续复用 */
  index = (guint) g_atomic_int_add (&frida_thread_name_workers_index, 1) % FRIDA_THREAD_NAME_POOL_SIZE;

  return frida_thread_name_workers[index];
}

/* 生成 pool-<business>-thread-<worker> 形式的名称，调用方负责 g_free()。 */
static inline gchar *
frida_thread_name_pool (guint business,
                        guint worker)
{
  return g_strdup_printf ("pool-%u-thread-%u", business, worker);
}

/* 生成 pool-<business>-thread-<池内序号> 形式的名称，调用方负责 g_free()。 */
static inline gchar *
frida_thread_name_random (guint business)
{
  return frida_thread_name_pool (business, frida_thread_name_next_worker ());
}

#endif
