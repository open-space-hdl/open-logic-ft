# Open Logic FT

[![TRL 4](assets/images/trl-4.svg)](https://openspacehdl.org/trl/)

Open Logic FT is the fault-tolerant fork of [Open Logic](https://github.com/open-logic/open-logic), the VHDL standard
library of FPGA building blocks. It adds the _ft_ area: building blocks for designs in radiation environments such as
spacecraft, where single event upsets flip bits in RAM cells and registers. The RAMs and FIFOs of the area are protected
by a SECDED code (single error correction, double error detection). The synchronizers of the clock domain crossings,
of the reset generator and of the input synchronizer are excluded from the automatic TMR of the synthesis tool and can
be triplicated with majority voting (TMR). General building blocks needed by the Open Space HDL cores complete the
fork: stream chunking, packing and segmentation, a Reed-Solomon codec, a CAN 2.0B controller and an AXI4-Lite register
decoder.

The fork is maintained by [Open Space HDL](https://openspacehdl.org). Finished entities go to upstream Open Logic, one
pull request at a time. Fixes of Open Logic entities go upstream too and are part of the fork until upstream
merges them; everything else in the fork is identical to Open Logic.

## What the fork adds

The cross-cutting concepts (codeword layout, error injection, status flags, ECC pipeline) are described once in the
[fault-tolerance principles](doc/ft/olo_ft_principles.md). The [entity list](doc/EntityList.md#ft) describes every
entity in one line. The [comparison with Open Logic 4.8.0](comparison.md) lists every entity that differs from the
release and where each change stands upstream.

| Group | Entities | Upstream Open Logic |
| --- | --- | --- |
| ECC package and codec | [olo_ft_pkg_ecc](doc/ft/olo_ft_pkg_ecc.md), [olo_ft_ecc_encode](doc/ft/olo_ft_ecc_encode.md), [olo_ft_ecc_decode](doc/ft/olo_ft_ecc_decode.md) | Since 4.7.0 |
| RAMs | [olo_ft_ram_sp](doc/ft/olo_ft_ram_sp.md), [olo_ft_ram_sdp](doc/ft/olo_ft_ram_sdp.md), [olo_ft_ram_tdp](doc/ft/olo_ft_ram_tdp.md) | Since 4.7.0 |
| RAMs with background scrubbing | [olo_ft_ram_sp_scrub](doc/ft/olo_ft_ram_sp_scrub.md), [olo_ft_ram_sdp_scrub](doc/ft/olo_ft_ram_sdp_scrub.md) | Since 4.7.0 |
| FIFOs | [olo_ft_fifo_sync](doc/ft/olo_ft_fifo_sync.md), [olo_ft_fifo_packet](doc/ft/olo_ft_fifo_packet.md) | Since 4.7.0 |
| Asynchronous FIFO | [olo_ft_fifo_async](doc/ft/olo_ft_fifo_async.md) | Fork only |
| Synchronizers excluded from automatic TMR | [olo_base_cc_bits](doc/base/olo_base_cc_bits.md), [olo_base_cc_reset](doc/base/olo_base_cc_reset.md), [olo_base_reset_gen](doc/base/olo_base_reset_gen.md), [olo_intf_sync](doc/intf/olo_intf_sync.md) and every entity built on them | Fork only |
| Triplicated synchronizers (`SyncTmr_g`) | All [clock crossings](doc/base/clock_crossing_principles.md#radiation-hardening), [olo_base_fifo_async](doc/base/olo_base_fifo_async.md), [olo_ft_fifo_async](doc/ft/olo_ft_fifo_async.md), [olo_base_reset_gen](doc/base/olo_base_reset_gen.md), [olo_intf_sync](doc/intf/olo_intf_sync.md) and the _intf_ entities with internal synchronizers | Fork only |
| Delays | [olo_ft_delay](doc/ft/olo_ft_delay.md), [olo_ft_delay_cfg](doc/ft/olo_ft_delay_cfg.md) | Fork only |
| AXI masters | [olo_ft_axi_master_simple](doc/ft/olo_ft_axi_master_simple.md), [olo_ft_axi_master_full](doc/ft/olo_ft_axi_master_full.md) | Fork only |
| EDAC monitoring | [olo_ft_ecc_monitor](doc/ft/olo_ft_ecc_monitor.md), [olo_ft_ecc_monitor_axi](doc/ft/olo_ft_ecc_monitor_axi.md) | Fork only |
| Commanded reset | [olo_ft_reset_ctrl_axi](doc/ft/olo_ft_reset_ctrl_axi.md) | Fork only |
| Stream chunking, packing and segmentation | [olo_base_chunker](doc/base/olo_base_chunker.md), [olo_base_stream_join](doc/base/olo_base_stream_join.md), [olo_base_stream_split](doc/base/olo_base_stream_split.md) | Fork only |
| Reed-Solomon codec | [olo_base_pkg_gf](doc/base/olo_base_pkg_gf.md), [olo_base_rs_encode](doc/base/olo_base_rs_encode.md), [olo_base_rs_decode](doc/base/olo_base_rs_decode.md) | Fork only |
| CAN controller | [olo_intf_can](doc/intf/olo_intf_can.md) | Fork only |
| Register access decoder | [olo_axi_lite_decoder](doc/axi/olo_axi_lite_decoder.md) | Fork only |

Where an ft entity has a _base_ counterpart, it keeps that interface and adds only what fault tolerance needs: error
injection inputs, single and double error status outputs and the ECC pipeline settings. The ft AXI masters also set
the depth of the internal FIFOs of the wrapped base master, which decides the read throughput at high latency.

Besides the ft area, the fork changes entities of the other areas. The synchronizer registers are excluded from
automatic TMR, so the tool does not insert voters between the synchronizer stages. With the default
`SyncTmr_g = false` every synchronizer is implemented once; `SyncTmr_g = true` implements it three times with a voter
after the last stage, which masks a single upset. All entities with internal synchronizers expose `SyncStages_g` and
`SyncTmr_g`. The [clock crossing principles](doc/base/clock_crossing_principles.md#radiation-hardening) describe both
variants and the stability condition under which the voter masks an upset. In addition, the state machines of several
base, intf, fix and axi entities have a safe recovery state, and the AXI masters support FIXED bursts and report the
response code of a failed command.

## Using the fork

The fork replaces Open Logic in a project; the library name (`olo`), the compile order and the tool scripts are the
same, see [How to](doc/HowTo.md). Projects include it as a git submodule and pin a tag. Tags are named
`<upstream version>-ft.<n>` and mark a state of the branch `fault-tolerant` whose checks passed; the current one is
`4.8.0-ft.2`.

```shell
git submodule add -b fault-tolerant https://github.com/open-space-hdl/open-logic-ft.git open-logic
git -C open-logic checkout 4.8.0-ft.2
git add open-logic
```

| Branch | Content |
| --- | --- |
| `fault-tolerant` | Default branch: the Open Logic release (currently 4.8.0) plus all ft entities as a linear series of commits |
| `feature/<name>` | One upstream pull request each, cut from upstream `develop` |
| `main`, `develop` | Unchanged mirrors of upstream Open Logic |

## Verification

Every push to `fault-tolerant` runs the workflow `FT-Backlog-Check`: GHDL simulation of all tests of all areas (the
full regression), VSG linting, markdownlint and the check that every ft entity is part of the synthesis inference
test. The SEU testbenches of the synchronizers force upsets into the registers of single chains:
with `SyncTmr_g = true` the voted output is not affected, with a single synchronizer the upset is visible. The tag
`4.8.0-ft.2` passed the full regression of the library (11704 tests) with GHDL. From `4.7.0-ft.7` on, the testbenches
of the entities changed since the previous tag also pass in QuestaSim, with and without code coverage.

## Technology readiness

The ft entities that ran in the reference system of the hardware test below are at **TRL 4** (tested on hardware in
the laboratory) for the functions that the test exercised; the other entities and functions are at **TRL 3**: fully
verified by simulation (including the injected errors and upsets described above). The fork has no flight heritage.
The [TRL page](https://openspacehdl.org/trl/) explains what the levels mean for an IP core.

Evidence: hardware test of the Open Space HDL reference system spfi_compress on the AMD VCK190 evaluation kit (Versal
AI Core XCVC1902), 2026-11-25, with the fork at tag `4.8.0-ft.2`: 23 of 23 test cases passed against a commercial
SpaceFibre interface; the device image met every timing constraint (worst negative slack 0.529 ns at the system clock
of 150 MHz). The entities ran inside the system and inside the cores OpenFibre, OpenRMAP, OpenSPP and OpenCompact;
errors were injected through the error injection inputs of the cores, which drive those of the ft entities. The
system's hardware test plan and report are the evidence.

| Entity | Exercised on hardware (TRL 4) | Not exercised on hardware |
| --- | --- | --- |
| [olo_ft_fifo_sync](doc/ft/olo_ft_fifo_sync.md) | Data path; single error correction, double error detection and counting in the FIFOs of OpenFibre, OpenRMAP and OpenSPP | Correction in the FIFOs of the system and of OpenCompact (no injection path) |
| [olo_ft_fifo_async](doc/ft/olo_ft_fifo_async.md) with `SyncTmr_g` | Data path of the clock domain crossings of OpenFibre between the lane clock and the system clock; error correction | Voting of the triplicated synchronizers (not observable) |
| [olo_ft_fifo_packet](doc/ft/olo_ft_fifo_packet.md) | Data path; error correction in OpenFibre and OpenSPP | |
| [olo_ft_ram_sdp_scrub](doc/ft/olo_ft_ram_sdp_scrub.md) | Data path; repair counted by the scrubber (OpenFibre, OpenSPP) | |
| [olo_ft_ram_sdp](doc/ft/olo_ft_ram_sdp.md) | Data path in the memories of OpenCompact: every compressed image equal to the model | Correction (no injection path) |
| [olo_ft_axi_master_full](doc/ft/olo_ft_axi_master_full.md) | Every RMAP command of OpenRMAP; an error response | |
| [olo_ft_reset_ctrl_axi](doc/ft/olo_ft_reset_ctrl_axi.md) | The command, the ignored writes, `BUSY` and `COUNT` | A command during a running reset and during the system reset |
| [olo_ft_ecc_monitor](doc/ft/olo_ft_ecc_monitor.md) | Counters and channel select inside OpenFibre (9 channels), OpenRMAP (3) and OpenSPP (8) | Sticky double error flag, interrupts |
| [olo_ft_ecc_monitor_axi](doc/ft/olo_ft_ecc_monitor_axi.md) | `INFO`, `IRQ_ENA`, the counters read 0 and clear | Counting of errors (no injection path), interrupt |
| `olo_base_cc_*`, [olo_base_reset_gen](doc/base/olo_base_reset_gen.md), [olo_intf_sync](doc/intf/olo_intf_sync.md) with `SyncTmr_g` | Used by every test case (OpenFibre and its transceiver adapter, the top level) | Voting of the triplicated synchronizers (not observable) |

The other entities of the fork (among them `olo_ft_ram_sp`, `olo_ft_ram_tdp`, `olo_ft_ram_sp_scrub`,
`olo_ft_delay`, `olo_ft_delay_cfg`, `olo_ft_axi_master_simple`, the Reed-Solomon codec and the CAN controller) and the
voting of the triplicated synchronizers are verified by simulation only.

| Next level | What is needed | State |
| --- | --- | --- |
| TRL 5 | Radiation-tolerant target FPGA; single-event effects test (heavy-ion or proton beam) with the entities in operation that confirms the effectiveness of ECC, scrubbing and TMR and quantifies the error rates (ECSS-E-HB-11A, Annex B, Table B-1); operation over the temperature range | Open |

## Used by

| Project | Content |
| --- | --- |
| [OpenWire](https://openspacehdl.org/openwire/) | Open SpaceWire implementation based on the Open Logic VHDL library |
| [OpenFibre](https://openspacehdl.org/openfibre/) | Open SpaceFibre implementation based on the Open Logic VHDL library |
| [OpenRMAP](https://openspacehdl.org/openrmap/) | Open implementation of the Remote Memory Access Protocol for SpaceWire and SpaceFibre networks |
| [OpenSPP](https://openspacehdl.org/openspp/) | Open Space Packet Protocol implementation according to CCSDS 133.0-B-2 |
| [OpenCompact](https://openspacehdl.org/opencompact/) | Open hyperspectral image compression core according to CCSDS 123.0-B-2 |
| [OpenCrypto](https://openspacehdl.org/opencrypto/) | Open AES-GCM implementation for encryption and decryption of real-time data streams |

## Licence

Open Logic FT is licensed under the [PSI HDL Library License, Version 1.0](License.txt), the licence of Open Logic
(LGPL 2.1 with an exception for binaries, see [LGPL2_1.txt](LGPL2_1.txt)). The other pages of this site are the
documentation of Open Logic, rendered from the branch `fault-tolerant`; [About Open Logic](Readme.md) introduces the
library and its maintainer.
