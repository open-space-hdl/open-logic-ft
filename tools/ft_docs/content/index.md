# Open Logic FT

[![TRL 3](assets/images/trl-3.svg)](https://openspacehdl.org/trl/)

Open Logic FT is the fault-tolerant fork of [Open Logic](https://github.com/open-logic/open-logic), the VHDL standard
library of FPGA building blocks. It adds the _ft_ area: building blocks for designs in radiation environments such as
spacecraft, where single event upsets flip bits in RAM cells and registers. The RAMs and FIFOs of the area are protected
by a SECDED code (single error correction, double error detection). All entities of all areas offer
[selectable TMR](doc/Tmr.md) (triple modular redundancy) in the source code: none, local (registers) or distributed
(registers, logic, voters and ports). General building blocks needed by the Open Space HDL cores complete the
fork: stream chunking, packing and segmentation, a Reed-Solomon codec, a CAN 2.0B controller and an AXI4-Lite register
decoder.

The fork is maintained by [Open Space HDL](https://openspacehdl.org). Its entities have the prefix `osh` instead of
`olo`, because their TMR generics are not compatible with Open Logic. The function, the other generics and the ports are
the ones of the Open Logic entities they are derived from. Fixes are ported by hand in both directions, because the
structure of the code differs.

## What the fork adds

The cross-cutting concepts (codeword layout, error injection, status flags, ECC pipeline) are described once in the
[fault-tolerance principles](doc/ft/osh_ft_principles.md). The [entity list](doc/EntityList.md#ft) describes every
entity in one line. The [comparison with Open Logic 4.8.0](comparison.md) lists every entity of the tag `4.8.0-ft.2`
that differs from the release and where each change stands upstream.

| Group | Entities | Upstream Open Logic |
| --- | --- | --- |
| Selectable TMR | [All synthesizable entities](doc/Tmr.md) | Fork only |
| ECC package and codec | [osh_ft_pkg_ecc](doc/ft/osh_ft_pkg_ecc.md), [osh_ft_ecc_encode](doc/ft/osh_ft_ecc_encode.md), [osh_ft_ecc_decode](doc/ft/osh_ft_ecc_decode.md) | Since 4.7.0 |
| RAMs | [osh_ft_ram_sp](doc/ft/osh_ft_ram_sp.md), [osh_ft_ram_sdp](doc/ft/osh_ft_ram_sdp.md), [osh_ft_ram_tdp](doc/ft/osh_ft_ram_tdp.md) | Since 4.7.0 |
| RAMs with background scrubbing | [osh_ft_ram_sp_scrub](doc/ft/osh_ft_ram_sp_scrub.md), [osh_ft_ram_sdp_scrub](doc/ft/osh_ft_ram_sdp_scrub.md) | Since 4.7.0 |
| FIFOs | [osh_ft_fifo_sync](doc/ft/osh_ft_fifo_sync.md), [osh_ft_fifo_packet](doc/ft/osh_ft_fifo_packet.md) | Since 4.7.0 |
| Asynchronous FIFO | [osh_ft_fifo_async](doc/ft/osh_ft_fifo_async.md) | Fork only |
| Synchronizers excluded from automatic TMR | [osh_base_cc_bits](doc/base/osh_base_cc_bits.md), [osh_base_cc_reset](doc/base/osh_base_cc_reset.md), [osh_base_reset_gen](doc/base/osh_base_reset_gen.md), [osh_intf_sync](doc/intf/osh_intf_sync.md) and every entity built on them | Fork only |
| Delays | [osh_ft_delay](doc/ft/osh_ft_delay.md), [osh_ft_delay_cfg](doc/ft/osh_ft_delay_cfg.md) | Fork only |
| AXI masters | [osh_ft_axi_master_simple](doc/ft/osh_ft_axi_master_simple.md), [osh_ft_axi_master_full](doc/ft/osh_ft_axi_master_full.md) | Fork only |
| EDAC monitoring | [osh_ft_ecc_monitor](doc/ft/osh_ft_ecc_monitor.md), [osh_ft_ecc_monitor_axi](doc/ft/osh_ft_ecc_monitor_axi.md) | Fork only |
| Commanded reset | [osh_ft_reset_ctrl_axi](doc/ft/osh_ft_reset_ctrl_axi.md) | Fork only |
| Stream chunking, packing and segmentation | [osh_base_chunker](doc/base/osh_base_chunker.md), [osh_base_stream_join](doc/base/osh_base_stream_join.md), [osh_base_stream_split](doc/base/osh_base_stream_split.md) | Fork only |
| Reed-Solomon codec | [osh_base_pkg_gf](doc/base/osh_base_pkg_gf.md), [osh_base_rs_encode](doc/base/osh_base_rs_encode.md), [osh_base_rs_decode](doc/base/osh_base_rs_decode.md) | Fork only |
| CAN controller | [osh_intf_can](doc/intf/osh_intf_can.md) | Fork only |
| Register access decoder | [osh_axi_lite_decoder](doc/axi/osh_axi_lite_decoder.md) | Fork only |

Where an ft entity has a _base_ counterpart, it keeps that interface and adds only what fault tolerance needs: error
injection inputs, single and double error status outputs and the ECC pipeline settings. The ft AXI masters also set
the depth of the internal FIFOs of the wrapped base master, which decides the read throughput at high latency.

Besides the ft area, the fork changes entities of the other areas. The synchronizer registers are excluded from
automatic TMR, so the tool does not insert voters between the synchronizer stages. With local or distributed TMR, every
synchronizer is implemented three times with a voter after the last stage, which masks a single upset. The
[clock crossing principles](doc/base/clock_crossing_principles.md#radiation-hardening) describe both variants and the
stability condition under which the voter masks an upset. All entities with internal synchronizers expose
`SyncStages_g`. In addition, the state machines of several base, intf, fix and axi entities have a safe recovery state,
and the AXI masters support FIXED bursts and report the response code of a failed command.

## Using the fork

The fork replaces Open Logic in a project; the library name (`olo`) and the tool scripts are the same, see
[How to](doc/HowTo.md). A design that uses Open Logic has to change the prefix of the entities and packages from `olo`
to `osh`, see [Differences to Open Logic](doc/Tmr.md#differences-to-open-logic). Projects include the fork as a git
submodule and pin a commit of the branch `feature/osh-selectable-tmr`. There are no tags with these entities yet.

```shell
git submodule add -b feature/osh-selectable-tmr https://github.com/open-space-hdl/open-logic-ft.git open-logic
git -C open-logic checkout <commit>
git add open-logic
```

The branch `fault-tolerant` and its tags (`<upstream version>-ft.<n>`, up to `4.8.0-ft.4`) contain the entities with the
prefix `olo`, of which only some offer TMR in the source code.

| Branch | Content |
| --- | --- |
| `fault-tolerant` | Default branch, close to Open Logic: the release 4.8.0 plus the ft entities, prefix `olo` |
| `feature/osh-selectable-tmr` | The entities with the prefix `osh` and selectable TMR, described on these pages |
| `feature/<name>` | One change each, for example an upstream pull request |
| `main`, `develop` | Unchanged mirrors of upstream Open Logic |

## Verification

All testbenches of all areas run in every TMR mode: none, local and distributed (with three RAMs and with a single RAM).
The workflow `HDL-Check` does this with NVC, `FT-Backlog-Check` runs all tests without TMR with GHDL, VSG linting and
markdownlint. Both run for pull requests; on this branch they have to be started by hand. In addition, the testbenches
`*_seu_tb` inject upsets into single copies of the registers and check that the voted outputs do not change.

## Technology readiness

The entities with the prefix `osh` are at **TRL 3**: verified by simulation, including injected errors and upsets.
They have not been tested on hardware. The fork has no flight heritage. The
[TRL page](https://openspacehdl.org/trl/) explains what the levels mean for an IP core.

The entities they are derived from reached **TRL 4** (tested on hardware in the laboratory) with the tag `4.8.0-ft.2`,
for the functions that the test exercised. This evidence does not carry over to the new entities, because the structure
of the code has changed. The hardware test has to be repeated for them.

### Hardware test of the tag 4.8.0-ft.2

Evidence: hardware test of the Open Space HDL reference system spfi_compress on the AMD VCK190 evaluation kit (Versal
AI Core XCVC1902), 2026-11-25, with the fork at tag `4.8.0-ft.2`: 23 of 23 test cases passed against a commercial
SpaceFibre interface; the device image met every timing constraint (worst negative slack 0.529 ns at the system clock
of 150 MHz). The entities ran inside the system and inside the cores OpenFibre, OpenRMAP, OpenSPP and OpenCompact;
errors were injected through the error injection inputs of the cores, which drive those of the ft entities. The
system's hardware test plan and report are the evidence.

| Entity | Exercised on hardware (TRL 4) | Not exercised on hardware |
| --- | --- | --- |
| `olo_ft_fifo_sync` | Data path; single error correction, double error detection and counting in the FIFOs of OpenFibre, OpenRMAP and OpenSPP | Correction in the FIFOs of the system and of OpenCompact (no injection path) |
| `olo_ft_fifo_async` with `SyncTmr_g` | Data path of the clock domain crossings of OpenFibre between the lane clock and the system clock; error correction | Voting of the triplicated synchronizers (not observable) |
| `olo_ft_fifo_packet` | Data path; error correction in OpenFibre and OpenSPP | |
| `olo_ft_ram_sdp_scrub` | Data path; repair counted by the scrubber (OpenFibre, OpenSPP) | |
| `olo_ft_ram_sdp` | Data path in the memories of OpenCompact: every compressed image equal to the model | Correction (no injection path) |
| `olo_ft_axi_master_full` | Every RMAP command of OpenRMAP; an error response | |
| `olo_ft_reset_ctrl_axi` | The command, the ignored writes, `BUSY` and `COUNT` | A command during a running reset and during the system reset |
| `olo_ft_ecc_monitor` | Counters and channel select inside OpenFibre (9 channels), OpenRMAP (3) and OpenSPP (8) | Sticky double error flag, interrupts |
| `olo_ft_ecc_monitor_axi` | `INFO`, `IRQ_ENA`, the counters read 0 and clear | Counting of errors (no injection path), interrupt |
| `olo_base_cc_*`, `olo_base_reset_gen`, `olo_intf_sync` with `SyncTmr_g` | Used by every test case (OpenFibre and its transceiver adapter, the top level) | Voting of the triplicated synchronizers (not observable) |

The other entities of that tag (among them `olo_ft_ram_sp`, `olo_ft_ram_tdp`, `olo_ft_ram_sp_scrub`,
`olo_ft_delay`, `olo_ft_delay_cfg`, `olo_ft_axi_master_simple`, the Reed-Solomon codec and the CAN controller) and the
voting of the triplicated synchronizers were verified by simulation only.

### Next levels

| Next level | What is needed | State |
| --- | --- | --- |
| TRL 4 | Hardware test of a system with the entities of the prefix `osh`, in the TMR modes to be used | Open |
| TRL 5 | Radiation-tolerant target FPGA; single-event effects test (heavy-ion or proton beam) with the entities in operation that confirms the effectiveness of ECC, scrubbing and TMR and quantifies the error rates (ECSS-E-HB-11A, Annex B, Table B-1); operation over the temperature range | Open |

## Used by

The projects below use the fork through a tag with the prefix `olo`.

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
documentation of Open Logic, adapted to the entities with the prefix `osh`; [About Open Logic](Readme.md) introduces the
library and its maintainer.
