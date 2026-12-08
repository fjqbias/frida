#ifndef __G_THREAD_NAME_H__
#define __G_THREAD_NAME_H__

#include "glib.h"

/*
 * 线程名格式：pool-<业务号>-thread-<序号>，与 frida-core 的
 * lib/base/frida-thread-name.h 保持一致。
 *
 * 序号来自下面这张预生成的 1-9 序号池：
 *   - 池首次使用时填充一次，填充完成后只读；
 *   - 取数用原子自增索引，路径上不取任何锁；
 *   - 索引耗尽后回绕复用同一批序号，不重新生成。
 *
 * 不能用 g_random_int_range()：它要抢 global_random 锁，而 GLib 的后台线程也会在
 * fork 出来的子进程里启动，子进程可能继承一把没有线程能释放的锁。
 */
#define G_THREAD_NAME_BUSINESS_GLIB 5

#define G_THREAD_NAME_POOL_SIZE 100

/* 每个编译单元各持有一份；填充后只读，fork 后子进程里读它不需要同步 */
static guint8 g_thread_name_workers[G_THREAD_NAME_POOL_SIZE];
static gint g_thread_name_workers_ready = FALSE;
static gint g_thread_name_workers_index = 0;
static gint g_thread_name_workers_seqno = 0;

static inline void
_g_thread_name_fill_workers (void)
{
  guint64 state;
  guint i;

  /* 种子只取本进程内的地址，再加一个原子计数，不读时钟也不进临界区 */
  state = (guint64) GPOINTER_TO_SIZE (g_thread_name_workers);
  state ^= (guint64) GPOINTER_TO_SIZE (&state) << 20;
  state ^= ((guint64) (guint) g_atomic_int_add (&g_thread_name_workers_seqno, 1)) << 40;
  if (state == 0)
    state = G_GUINT64_CONSTANT (0x9e3779b97f4a7c15);

  for (i = 0; i < G_THREAD_NAME_POOL_SIZE; i++)
  {
    state ^= state << 13;
    state ^= state >> 7;
    state ^= state << 17;
    g_thread_name_workers[i] = (guint8) (1 + state % 9);
  }

  g_atomic_int_set (&g_thread_name_workers_ready, TRUE);
}

/* 取下一个序号（1-9）。首次并发调用可能重复填充一次，写入的仍是合法值。 */
static inline guint
_g_thread_name_next_worker (void)
{
  guint index;

  if (G_UNLIKELY (!g_atomic_int_get (&g_thread_name_workers_ready)))
    _g_thread_name_fill_workers ();

  index = (guint) g_atomic_int_add (&g_thread_name_workers_index, 1) % G_THREAD_NAME_POOL_SIZE;

  return g_thread_name_workers[index];
}

/* 生成 pool-<business>-thread-<池内序号>，调用方负责 g_free()。 */
static inline gchar *
_g_thread_name_random (guint business)
{
  return g_strdup_printf ("pool-%u-thread-%u", business,
      _g_thread_name_next_worker ());
}

#endif
