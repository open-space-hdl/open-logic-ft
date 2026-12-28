<img src="../Logo.png" alt="Logo" width="400">

# osh_intf_sync

[Back to **Entity List**](../EntityList.md)

## Source Code

VHDL Source: [osh_intf_sync_core](../../src/intf/vhdl/osh_intf_sync_core.vhd)

## Description

This component implements a N-stage synchronizer for synchronizing external signals to the internal clock. It also sets
all the attributes required for proper synthesis.

Note that this synchronizer does not guarantee that all bits arrive in the same clock cycle at the destination clock
domain, therefore it can only be used for independent single-bit signals. Do not use it to transfer multi-bit signals
(e.g. numbers) where it is important that all the bits are updated in the same clock cycle.

It is suggested to use this entity only for synchronizing external signals. For synchronizing FPGA internal signals
between clocks, the clock crossings in _base_ shall be used (_osh_base_cc_..._).

For _AMD_ tools (_Vivado_) an automatic constraint file exists, which automatically identifies all _osh_intf_sync_
instances and constrains them correctly. To use the automatic constraints file, follow the steps described in
[clock crossing principles](../base/clock_crossing_principles.md) but use the constraints file
`source <path-to-open-logic>/src/intf/tcl/constraints_amd.tcl`

**Note:** Automatic constraining currently only works for _AMD_ tools (_Vivado_). Manual
constraints are required for other tools.

**Note:** For using _Open Logic_ from  in Vivado, manual constraints are required for Versions prior to 2024.2.
Automatic constraining currently only works for verilog only since 2024.2.

## Generics

| Name         | Type      | Default | Description                                                  |
| :----------- | :-------- | ------- | :----------------------------------------------------------- |
| Width_g      | positive  | 1       | Number of data bits to implement the synchronizer for        |
| RstLevel_g   | std_logic | '0'     | Value to set the synchronizer registers to upon reset. <br />Usually this does not play any role but if the value does not match the idle-state of the synchronized signal, a pulse is observed in the first two clock cycles after reset. This can be avoided by setting _RstLevel_g_ to the idle-state of the signals synchronized. |
| SyncStages_g | positive  | 2       | Number of synchronization stages. <br />Range: 2 ... 4       |
| AsyncReset_g | boolean   | false   | **false**: synchronous reset<br>**true**: asynchronous reset, every register is reset<br>See [Reset Style](../base/reset_style.md) |
| ResetAll_g   | boolean   | false   | Reset of every register. No effect: this entity resets every register in any case. |
| Tmr_g        | string    | "NONE"  | **"NONE"**: no TMR<br>**"LOCAL"**: local TMR, every register three times with a majority voter. Synchronizers: see [clock crossing principles](../base/clock_crossing_principles.md#triplicated-synchronizers)<br>Distributed TMR: see [Selectable TMR](../Tmr.md) |

## Interfaces

| Name      | In/Out | Length    | Default | Description                                                  |
| :-------- | :----- | :-------- | ------- | :----------------------------------------------------------- |
| Clk       | in     | 1         | -       | Clock                                                        |
| Rst       | in     | 1         | '0'     | Reset input (high-active, synchronous to _Clk_)<br />For synchronizers the reset is normally not required. |
| DataAsync | in     | _Width_g_ | -       | Vector of independent input bits (asynchronous external input). |
| DataSync  | out    | _Width_g_ | N/A     | Vector of synchronized output bits (synchronous to _Clk_)    |

## Architecture

The signal is synchronized using an ordinary N-stage synchronizer.

In most cases, the default value of two synchronization stages is fine. However, in special cases more stages might be
required to increase MTBF.

The VHDL code contains all synthesis attributes required to ensure correct behavior of tools (e.g. avoid mapping of the
synchronizer FFs into shift registers) for all supported tools.

The synchronizer FFs are excluded from automatic TMR, see
[clock crossing principles](../base/clock_crossing_principles.md#radiation-hardening). With local or distributed
TMR, the synchronizer is implemented three times and followed by a bitwise majority voter. An upset is then masked in
all cases if every level of _DataAsync_ is held for at least two clock cycles of _Clk_.
