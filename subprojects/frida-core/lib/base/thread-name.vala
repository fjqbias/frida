namespace Frida {
	/**
	 * 线程名规则，与 lib/base/frida-thread-name.h 保持完全一致。
	 *
	 * 名称固定为 pool-<业务号>-thread-<随机号>：
	 *   - 业务号取 1-9，标识线程用途；
	 *   - 随机号取 1-9，模拟线程池内的工作线程序号，每次创建随机取值。
	 *
	 * 完整名称恒为 15 字节，不会超过 GLib 内部 char name[16] 与 Linux
	 * TASK_COMM_LEN(16) 的上限，因此在 ps -T 里看到的就是完整名称。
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

		public string pool (uint business, uint worker) {
			return "pool-%u-thread-%u".printf (business, worker);
		}

		public string random (uint business) {
			return pool (business, (uint) Random.int_range (1, 10));
		}
	}
}
