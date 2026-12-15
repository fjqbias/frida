namespace Frida.ZymbiotePatchesTest {
	[CCode (cname = "MAP_ANONYMOUS", cheader_filename = "sys/mman.h")]
	private extern const int MAP_ANONYMOUS;

	private int main (string[] args) {
		GLib.Test.init (ref args);
		GLib.Test.add_func ("/ZymbiotePatches/restore-owned-pointer", restore_owned_pointer);
		GLib.Test.add_func ("/ZymbiotePatches/preserve-restored-pointer", preserve_restored_pointer);
		GLib.Test.add_func ("/ZymbiotePatches/preserve-third-party-pointer", preserve_third_party_pointer);
		GLib.Test.add_func ("/ZymbiotePatches/fallback-for-unmapped-original", fallback_for_unmapped_original);
		GLib.Test.add_func ("/ZymbiotePatches/fallback-for-non-executable-original", fallback_for_non_executable_original);
		GLib.Test.add_func ("/ZymbiotePatches/validate-before-restoring-payload", validate_before_restoring_payload);
		GLib.Test.add_func ("/ZymbiotePatches/restore-mutated-payload", restore_mutated_payload);
		GLib.Test.add_func ("/ZymbiotePatches/explicit-original", explicit_original);
		GLib.Test.add_func ("/ZymbiotePatches/child-unload-keeps-parent-backup", child_unload_keeps_parent_backup);
		return GLib.Test.run ();
	}

	private void restore_owned_pointer () {
		try {
			var f = new Fixture ();
			f.apply ();
			f.revert ();
			f.assert_pointer (f.original);
			f.assert_payload_restored ();
			f.revert ();
			f.assert_pointer (f.original);
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private void preserve_restored_pointer () {
		try {
			var f = new Fixture ();
			f.apply ();
			f.unload_original ();
			f.write_pointer (f.fallback);
			f.revert ();
			f.assert_pointer (f.fallback);
			f.assert_payload_restored ();
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private void preserve_third_party_pointer () {
		try {
			var f = new Fixture ();
			f.apply ();
			f.write_pointer (f.original + 16);
			f.revert ();
			f.assert_pointer (f.original + 16);
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private void fallback_for_unmapped_original () {
		try {
			var f = new Fixture ();
			f.apply ();
			f.unload_original ();
			f.revert ();
			f.assert_pointer (f.fallback);
			f.assert_payload_restored ();
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private void fallback_for_non_executable_original () {
		try {
			var f = new Fixture ();
			f.write_pointer (f.slot + 32);
			f.apply ();
			f.revert ();
			f.assert_pointer (f.fallback);
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private void validate_before_restoring_payload () {
		try {
			var f = new Fixture ();
			f.apply (new Bytes (f.pointer_bytes (0)));
			f.unload_original ();
			try {
				f.revert ();
				assert_not_reached ();
			} catch (Error.NOT_SUPPORTED e) {
				f.assert_pointer (f.replacement);
				assert_cmpuint (f.memory[0], CompareOperator.EQ, 0xcc);
			}
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private void restore_mutated_payload () {
		try {
			var f = new Fixture ();
			f.apply ();
			f.memory[4] = 0x42;
			f.revert ();
			f.assert_payload_restored ();
			f.assert_pointer (f.original);
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private void explicit_original () {
		try {
			var f = new Fixture ();
			f.write_pointer (f.replacement);
			f.patches.apply_pointer (f.pointer_bytes (f.replacement), f.fd, f.slot,
				new Bytes (f.pointer_bytes (f.fallback)), new Bytes (f.pointer_bytes (f.original)));
			f.revert ();
			f.assert_pointer (f.original);
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private void child_unload_keeps_parent_backup () {
		try {
			var f = new Fixture ();
			f.apply ();
			var child = Posix.fork ();
			assert (child != -1);
			if (child == 0) {
				// fork 前打开的 /proc/self/mem 仍指向父进程的 mm，子进程必须重新打开。
				f.open_memory ();
				f.unload_original ();
				f.write_pointer (f.fallback);
				f.revert ();
				f.assert_pointer (f.fallback);
				f.assert_payload_restored ();
				Posix._exit (0);
			}

			int status;
			assert (Posix.waitpid (child, out status, 0) == child);
			assert_cmpint (status, CompareOperator.EQ, 0);
			f.assert_pointer (f.replacement);
			f.revert ();
			f.assert_pointer (f.original);
			f.assert_payload_restored ();
		} catch (GLib.Error e) {
			error ("%s", e.message);
		}
	}

	private class Fixture {
		public ZymbiotePatches patches = new ZymbiotePatches ();
		public FileDescriptor fd;
		public uint8 * memory;
		public uint64 original;
		public uint64 fallback;
		public uint64 slot;
		public uint64 replacement;

		private size_t page_size;
		private bool original_unloaded;

		public Fixture () throws Error {
			page_size = (size_t) Posix.sysconf (Posix._SC_PAGESIZE);
			memory = map_page (Posix.PROT_READ | Posix.PROT_WRITE);
			original = (uint64) map_page (Posix.PROT_READ | Posix.PROT_EXEC);
			fallback = (uint64) map_page (Posix.PROT_READ | Posix.PROT_EXEC);
			slot = (uint64) memory + 128;
			replacement = (uint64) memory + 32;
			Memory.set (memory, 0xa5, 16);
			open_memory ();
			write_pointer (original);
		}

		~Fixture () {
			Posix.munmap (memory, page_size);
			if (!original_unloaded)
				Posix.munmap ((void *) original, page_size);
			Posix.munmap ((void *) fallback, page_size);
		}

		public void open_memory () {
			var handle = Posix.open ("/proc/self/mem", Posix.O_RDWR);
			assert (handle != -1);
			fd = new FileDescriptor (handle);
		}

		public void apply (Bytes? fallback = null) throws Error {
			var payload = new uint8[16];
			Memory.set (payload, 0xcc, payload.length);
			patches.apply (payload, fd, (uint64) memory);
			patches.apply_pointer (pointer_bytes (replacement), fd, slot,
				(fallback != null) ? fallback : new Bytes (pointer_bytes (this.fallback)));
		}

		public void revert () throws Error {
			patches.revert (fd, Posix.getpid ());
		}

		public void unload_original () {
			assert (Posix.munmap ((void *) original, page_size) == 0);
			original_unloaded = true;
		}

		public void write_pointer (uint64 value) throws Error {
			fd.pwrite_all (pointer_bytes (value), slot);
		}

		public uint8[] pointer_bytes (uint64 value) {
			var bytes = new uint8[sizeof (void *)];
			(new Buffer (new Bytes.static (bytes), ByteOrder.HOST, (uint) sizeof (void *))).write_pointer (0, value);
			return bytes;
		}

		public void assert_pointer (uint64 expected) throws Error {
			var bytes = new uint8[sizeof (void *)];
			fd.pread_all (bytes, slot);
			var actual = (new Buffer (new Bytes.static (bytes), ByteOrder.HOST, (uint) sizeof (void *))).read_pointer (0);
			assert (actual == expected);
		}

		public void assert_payload_restored () {
			for (uint i = 0; i != 16; i++)
				assert_cmpuint (memory[i], CompareOperator.EQ, 0xa5);
		}

		private void * map_page (int protection) {
			void * result = Posix.mmap (null, page_size, protection, Posix.MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
			assert (result != Posix.MAP_FAILED);
			return result;
		}
	}
}
