"""Regression tests for the isolated Linux TUN integration check."""

import unittest
from unittest.mock import patch

import check_linux_tun as tun


class LinuxTunTest(unittest.TestCase):
    def test_waits_for_ipv6_and_accepts_disabled_ipv6(self):
        for addresses in (["inet6 fe80::1 tentative", "inet6 fe80::1"], [""]):
            with patch.object(tun, "ip", side_effect=addresses) as read, patch.object(tun.time, "sleep"):
                tun.wait_for_uplink("client")
                self.assertEqual(read.call_count, len(addresses))

    def test_permanent_tentative_address_fails(self):
        with patch.object(tun, "ip", return_value="tentative"), patch.object(tun.time, "monotonic", side_effect=[0, 5]):
            with self.assertRaisesRegex(AssertionError, "still tentative"):
                tun.wait_for_uplink("client")

    def test_delayed_link_and_rule_cleanup_must_finish_together(self):
        initial = {"IPv4 rules": "original"}
        with patch.object(tun, "ip", side_effect=["yotavpn0", "lo", "lo"]), patch.object(
            tun, "routing_state", side_effect=[initial, {"IPv4 rules": "extra"}, initial]
        ), patch.object(tun.time, "sleep") as sleep:
            tun.wait_for_cleanup("client", initial)
            self.assertEqual(sleep.call_count, 2)

    def test_residual_links_rules_and_routes_fail(self):
        baseline = {"IPv4 rules": "v4", "IPv6 rules": "v6", "routes": "default"}
        for key in ("yotavpn0", *baseline):
            with self.subTest(key=key):
                links = "yotavpn0" if key == "yotavpn0" else "lo"
                current = baseline if key == "yotavpn0" else {**baseline, key: "leaked"}
                with patch.object(tun, "ip", return_value=links), patch.object(tun, "routing_state", return_value=current):
                    with self.assertRaisesRegex(AssertionError, key):
                        tun.wait_for_cleanup("client", baseline, timeout=0)


if __name__ == "__main__":
    unittest.main()
