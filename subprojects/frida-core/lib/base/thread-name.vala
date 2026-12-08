namespace Frida {
	/**
	 * 线程名格式：pool-<业务号>-thread-<序号>，业务号取 1-9 标注线程用途。
	 *
	 * 序号由 C 侧的序号池给出（见 lib/base/frida-thread-name.h）：池在首次使用时
	 * 填充一次，填充完成后只读；取数用原子索引，索引耗尽后回绕复用。这里不用
	 * GLib.Random，是因为它要抢全局随机数锁，而线程命名会发生在 fork 出来的子进程
	 * 里，那把锁在子进程里可能没有线程能释放。
	 */
	namespace ThreadNames {
		public const uint MAIN_LOOP = 1;
		public const uint AGENT = 2;
		public const uint GADGET = 3;
		public const uint SCRIPT_SCHEDULER = 4;
		public const uint GLIB = 5;
		public const uint HOST_BACKEND = 6;
		public const uint P2P = 7;
		public const uint NATIVE_BACKEND = 8;
		public const uint GUM = 9;

		/* 返回值由 Vala 负责释放（C 侧用 g_strdup_printf 分配）。 */
		[CCode (cname = "frida_thread_name_pool", cheader_filename = "frida-thread-name.h")]
		public extern string pool (uint business, uint worker);

		[CCode (cname = "frida_thread_name_random", cheader_filename = "frida-thread-name.h")]
		public extern string random (uint business);
	}
}
