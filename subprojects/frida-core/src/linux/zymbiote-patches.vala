namespace Frida {
	internal sealed class ZymbiotePatches {
		private Gee.List<Entry> entries = new Gee.ArrayList<Entry> ();

		public void apply (uint8[] patch, FileDescriptor fd, uint64 address, Bytes? original = null) throws Error {
			apply_patch (patch, fd, address, original, null);
		}

		public void apply_pointer (uint8[] patch, FileDescriptor fd, uint64 address, Bytes fallback,
				Bytes? original = null) throws Error {
			assert (patch.length == 4 || patch.length == 8);
			assert (fallback.get_size () == patch.length);

			apply_patch (patch, fd, address, original, fallback);
		}

		private void apply_patch (uint8[] patch, FileDescriptor fd, uint64 address, Bytes? original, Bytes? fallback)
				throws Error {
			Bytes? orig = original;
			if (orig == null) {
				var buf = new uint8[patch.length];
				fd.pread_all (buf, address);
				orig = new Bytes.take ((owned) buf);
			}
			assert (orig.get_size () == patch.length);

			fd.pwrite_all (patch, address);

			entries.add (new Entry () {
				address = address,
				original = orig,
				replacement = (fallback != null) ? new Bytes (patch) : null,
				fallback = fallback,
			});
		}

		public void revert (FileDescriptor fd, uint pid) throws Error {
			ProcMapsSnapshot? maps = null;
			var restorations = new Gee.ArrayList<Restoration> ();

			// 目标进程已停止：先检查全部指针，避免校验失败时已撤掉 payload。
			for (int i = entries.size - 1; i >= 0; i--) {
				var e = entries[i];
				Bytes original = e.original;
				if (e.replacement != null) {
					var current = new uint8[e.replacement.get_size ()];
					fd.pread_all (current, e.address);

					// Zygisk 等组件可能已在子进程恢复该槽，不能复活父进程的旧 Hook。
					if (Memory.cmp (current, e.replacement.get_data (), current.length) != 0)
						continue;

					if (maps == null)
						maps = ProcMapsSnapshot.from_pid (pid);
					if (!is_executable_pointer (original, maps)) {
						// 原 Hook 已卸载时，使用准备阶段从系统 ELF 解析的原函数。
						if (!is_executable_pointer (e.fallback, maps))
							throw new Error.NOT_SUPPORTED ("Unable to restore zymbiote pointer at 0x%"
								+ uint64.FORMAT_MODIFIER + "x", e.address);
						original = e.fallback;
					}
				}

				restorations.add (new Restoration () {
					address = e.address,
					bytes = original,
				});
			}

			// 与安装顺序相反：先撤掉入口指针，最后恢复含可变运行状态的代码页。
			foreach (var r in restorations)
				fd.pwrite_all (r.bytes.get_data (), r.address);
		}

		private static bool is_executable_pointer (Bytes pointer, ProcMapsSnapshot maps) {
			var address = (new Buffer (pointer, ByteOrder.HOST, (uint) pointer.get_size ())).read_pointer (0);
			var mapping = maps.find_mapping (address);
			return mapping != null && mapping.executable;
		}

		private class Entry {
			public uint64 address;
			public Bytes original;
			public Bytes? replacement;
			public Bytes? fallback;
		}

		private class Restoration {
			public uint64 address;
			public Bytes bytes;
		}
	}
}
