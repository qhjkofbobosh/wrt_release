# Feed QA snapshots

These files are immutable upstream inputs, not replacement implementations.

- `tcping.Makefile`: https://api.github.com/repos/Openwrt-Passwall/openwrt-passwall-packages/contents/tcping/Makefile?ref=main; Git blob `e4b867596b027a57a4ad492fcebe8daad0c85e9b`.
- `cups.Makefile`: https://api.github.com/repos/kenzok8/small-package/contents/cups/Makefile; Git blob `24df4ae4f89a97fe4666d385b6eca3de223c80dd`.
- `luci.mk`: immortalwrt/luci, Git blob `e95d73e38de1494017ed233cbf2b6ab18e211003`.

Captured on 2026-11-26. Upstream license and copyright headers are retained.
The CUPS fixture removes only the two spaces on blank line 110 to satisfy the repository whitespace check; all semantic lines are unchanged.

Run `bash tests/feed_sync.sh` for the offline root/sparse synchronization cases.
Run `bash tests/feed_index.sh /path/to/immortalwrt` with an upstream tree containing include, scripts, config, target, package, tools, toolchain and the root Makefiles. This runs real feed scanning and installation without compiling firmware.
The TCPing and CUPS Makefiles and LuCI rules are real inputs. Unchanged external catalogs use dependency doubles; their package implementations are outside this test.
`UPDATE_SCRIPT`, `CUSTOM_FEED_MODULE` and `FEED_SYNC_MODULE` support mutated copies without editing production files. `EVIDENCE_DIR` retains the generated index.

## VIKINGYFY ImmortalWrt Wi-Fi source fixtures

These fixtures are immutable upstream inputs for the VIKINGYFY `owrt` source
isolation and zero-fuzz patch tests.

- Source: `VIKINGYFY/immortalwrt` branch `owrt`, commit
  `734063f4543ac9dff62f2592839f16a2b060e65d`.
- `vikingyfy-owrt-mac80211.uc`:
  `package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc`,
  blob `d9d90fd4638eb1fe5cb9e8c82e24d90b2b284f52`.
- `vikingyfy-owrt-10-wifi-detect`:
  `package/network/config/wifi-scripts/files/etc/hotplug.d/ieee80211/10-wifi-detect`,
  blob `1be470a438d365f3b5da51ba6d0769ea336f8641`.

The VIKINGYFY patch test copies these files unchanged before invoking the real
`fix_default_set()` branch and verifies the hotplug script remains byte-identical.

## OpenWrt PBR 1.2.4-2 fixtures

These fixtures are immutable upstream inputs for verifying `install_pbr_cmcc()`
against `pbr 1.2.4-2` (where the Netflix user include moved to `.uc`).

- Source: `openwrt/packages` branch `master`, commit
  `29ddb79f928677fe7f3b7ddd2a75b280b89ea334`, captured on 2026-12-09.
- `pbr-1.2.4.Makefile`: `net/pbr/Makefile`,
  blob `a9378c47ca031d0b6621c5b4d9d172069b7885fb`.
- `pbr-1.2.4.config`: `net/pbr/files/etc/config/pbr`,
  blob `2fae9ee166ed71e49550bf226bf17f2af5333435`.

## NetWiz automatic service wakeup (#235)

`huchd0/luci-app-netwiz` master at `e4fab9c191d8c554be87fd9539069cc075a05836`
(1.7.5, 2026-12-24), under `luci-app-netwiz/root/usr/libexec/rpcd/`:

- `netwiz`: lines 1–4 and 49–78, blob `054d81840ad8217b33456e8affe13194c886d212`.
- `netwiz_dev`: lines 1–4 and 23–44, blob `d44f6526abdb271b0cccd26b263581a6578feb54`.

These excerpts retain the complete wakeup functions, with whitespace on blank
lines removed. `tests/netwiz.sh` reinserts blank lines to match upstream line
numbers and restores the blank-line whitespace during staging. Run
`bash tests/netwiz.sh` to exercise them against isolated services.

## PassWall include generation guard

`Openwrt-Passwall/openwrt-passwall` branch `main` commit
`3009de22fb6e7d9d3fe919a6c401e859f91bd2ce` (PKG_VERSION 26.12.26), captured on
2026-12-30:

- `passwall-nftables-gen_include.sh`: lines 1761–1788 of
  `luci-app-passwall/root/usr/share/passwall/nftables.sh` (the complete
  `gen_include()` function).

`tests/passwall.sh` pads the excerpt with 1760 leading blank lines, applies
`wrt_core/patches/passwall-include-guard.patch` with zero fuzz, and exercises
the patched function against stub `nft`/`uci`/update commands. The NetWiz
safety scripts under `wrt_core/files/netwiz/` are local replacements derived
from `huchd0/luci-app-netwiz` at the same `e4fab9c191d8c554be87fd9539069cc075a05836`
commit and are verified by `tests/netwiz_safety.sh`.

## qca-nss-ecm fw4 include

`laipeng668/nss-packages` branch `NSS-LibWrt`, commit
`de95d0eec5fe9ddb541148f4fca0887fb9990d5b` (2026-12-29), captured on 2026-12-30:

- `qca-nss-ecm.Makefile`: `qca-nss-ecm/Makefile`,
  blob `2e73201b178dcc0e9d0b7f365102d9d0b0c7c44f`.
- `qca-nss-ecm.defaults`: `qca-nss-ecm/files/qca-nss-ecm.defaults`,
  blob `40a5c4fe6f7a213069cb272c6e27b6c43114071f`.

`tests/ecm_rate_limit.sh` copies these fixtures into a temporary
`feeds/nss_packages/qca-nss-ecm` package, runs the real
`fix_qca_nss_ecm_fw4_include()`, verifies the nftables include files and Makefile
anchors, then checks the rewritten `99-qca-nss-ecm` script against stub `uci`
for both fw4 and fw3 firewall layouts.
