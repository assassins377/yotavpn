import io
import runpy
import unittest
from pathlib import Path
from unittest.mock import patch, call
from subprocess import CalledProcessError

guard = runpy.run_path(str(Path(__file__).with_name("yota-guard.py")))
rules = guard["rules"]
main = guard["main"]


class GuardTest(unittest.TestCase):
    def test_exact_exceptions(self):
        batch = rules("192.0.2.1", 443, 7)
        self.assertIn("policy drop", batch)
        self.assertIn('meta oif 7 meta oifname "yotavpn0" accept', batch)
        self.assertNotIn("meta oif 7 accept", batch)
        for proto in ["tcp", "udp"]:
            self.assertIn("ip daddr 192.0.2.1 " + proto + " dport 443 accept", batch)
        self.assertNotIn("established", batch)
        self.assertNotIn("flush", batch)

    def test_refuses_unrelated_tun_with_same_address(self):
        other = b'[{"ifname":"tun0","ifindex":7,"addr_info":[{"local":"172.19.0.1","prefixlen":30}]}]'
        with patch.dict(main.__globals__, tool=lambda _: "/usr/sbin/ip"), \
             patch("subprocess.check_output", return_value=other):
            with self.assertRaisesRegex(ValueError, "yotavpn0"):
                guard["tunnel"]()

    def test_rejects_bad_inputs(self):
        for addr in ["127.0.0.1", "host", "::1", "0.0.0.0", "224.1.1.1", "192.0.2.1; drop"]:
            with self.assertRaises(ValueError):
                rules(addr, 443, 7)
        for port in [-1, 0, 65536, "443"]:
            with self.assertRaises(ValueError):
                rules("192.0.2.1", port, 7)

    def test_ui_cancel_and_pipe_close(self):
        for cancelled in (True, False):
            with patch.dict(main.__globals__, tunnel=lambda: 7, tool=lambda _: "/usr/sbin/nft"), \
                 patch("os.geteuid", return_value=0), patch("sys.stdin", io.StringIO()), \
                 patch("signal.signal"), patch("signal.pthread_sigmask"), \
                 patch("select.select", return_value=([1] if cancelled else [], [], [])), \
                 patch("sys.stdout", new_callable=io.StringIO) as out, patch("subprocess.run") as run:
                main(["--ui", "192.0.2.1", "443"])
                if cancelled:
                    run.assert_not_called()
                    self.assertEqual(out.getvalue(), "")
                else:
                    self.assertEqual(out.getvalue(), "LOCKED\nUnlocked\n")
                    self.assertEqual(run.call_count, 2)
                    self.assertEqual(run.call_args.args[0][1:], ["delete", "table", "inet", "yotavpn_guard_v1"])

    def test_ownership_and_cleanup(self):
        for confirm, collision, expected in [("NO", False, 0), ("LOCK", True, 1), ("LOCK", False, 2)]:
            with patch.dict(main.__globals__, tunnel=lambda: 7, tool=lambda _: "/usr/sbin/nft"), \
                 patch("os.geteuid", return_value=0), patch("sys.stdin.isatty", return_value=True), \
                 patch("signal.signal"), patch("signal.pthread_sigmask"), patch("builtins.print"), \
                 patch("builtins.input", side_effect=[confirm, EOFError()]), patch("subprocess.run") as run:
                if collision:
                    run.side_effect = CalledProcessError(1, "nft")
                    with self.assertRaises(CalledProcessError):
                        main(["192.0.2.1", "443"])
                elif confirm == "LOCK":
                    with self.assertRaises(EOFError):
                        main(["192.0.2.1", "443"])
                    self.assertEqual(run.call_args, call(["/usr/sbin/nft", "delete", "table", "inet",
                                                          "yotavpn_guard_v1"], check=True))
                else:
                    main(["192.0.2.1", "443"])
                self.assertEqual(run.call_count, expected)


if __name__ == "__main__":
    unittest.main()
