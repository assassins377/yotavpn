import os
import unittest

from measure_linux_window import memory_breakdown, summarize_mappings


class LinuxMemoryTest(unittest.TestCase):
    def test_rollup_separates_shared_pages_from_resident_mappings(self):
        names = ["[heap]", "", "/lib/libapp.so", "/lib/libflutter_linux_gtk.so",
                 "/lib/libyotacore.so", "/lib/libLLVM.so.19.1", "/private/user name"]
        lines = []
        for name in names:
            lines += [f"ac00-bd00 r--p 00000000 00:01 15 {name}", "Rss: 1024 kB",
                      "Pss: 512 kB", "Private_Clean: 128 kB", "Private_Dirty: 128 kB",
                      "SwapPss: 444 kB", "Pss_Dirty: 222 kB"]
        result = summarize_mappings(lines)
        self.assertEqual(result["rss_mib"], 7)
        self.assertEqual(result["pss_mib"], 3.5)
        self.assertEqual(result["private_mib"], 1.75)
        for group in ("heap", "anonymous", "app_aot", "flutter_engine", "embedded_core", "llvm", "other"):
            self.assertEqual(result[group + "_mib"], 1)
        self.assertNotIn("user name", str(result))

    @unittest.skipUnless(os.path.exists("/proc/self/smaps"), "requires procfs smaps")
    def test_real_process_memory(self):
        result = memory_breakdown(os.getpid())
        self.assertGreater(result["pss_mib"], 0)
        self.assertLessEqual(result["pss_mib"], result["rss_mib"])


if __name__ == "__main__":
    unittest.main()
