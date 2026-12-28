<img src="../Logo.png" alt="Logo" width="400">

# osh_ft_fifo_sync

[Back to **Entity List**](../EntityList.md)

## Source Code

VHDL Source: [osh_ft_fifo_sync_core](../../src/ft/vhdl/osh_ft_fifo_sync_core.vhd)

## Description

> [!NOTE]
> _ft_ entities protect only RAM storage contents (by ECC). All regular logic (LUTs and flip-flops, including control
> logic, counters and pipeline registers) needs **TMR (Triple Modular Redundancy)**: either the one of the entity
> (see [Selectable TMR](../Tmr.md)) or the one of the synthesis tool. Without TMR, upsets in this logic are not
> covered. See [Protection Scope](./osh_ft_principles.md#protection-scope) for details.

This component implements an **ECC-protected synchronous FIFO** using SECDED (Single Error Correction, Double Error
Detection) Hamming code. The interface and behavior match [osh_base_fifo_sync](../base/osh_base_fifo_sync.md).

The ECC is transparent to the user: data is automatically encoded on write and decoded/corrected on read. Error status
flags indicate whether a single-bit error was corrected or a double-bit error was detected.

## Generics

| Name            | Type      | Default | Description                                                  |
| :-------------- | :-------- | ------- | :----------------------------------------------------------- |
| Width_g         | positive  | -       | Number of data bits per FIFO entry. The internal FIFO is wider to accommodate ECC parity bits. |
| Depth_g         | positive  | -       | Number of entries the FIFO has                               |
| AlmFullOn_g     | boolean   | false   | Enable almost-full flag                                      |
| AlmFullLevel_g  | natural   | 0       | Almost-full threshold level                                  |
| AlmEmptyOn_g    | boolean   | false   | Enable almost-empty flag                                     |
| AlmEmptyLevel_g | natural   | 0       | Almost-empty threshold level                                 |
| RamStyle_g      | string    | "auto"  | Controls the RAM implementation resource                     |
| RamBehavior_g   | string    | "RBW"   | Controls the RAM behavior. "RBW" or "WBR"                    |
| ReadyRstState_g | std_logic | '1'     | Value of _In_Ready_ during reset. Behaves exactly as in [osh_base_fifo_sync](../base/osh_base_fifo_sync.md). |
| AsyncReset_g    | boolean   | false   | **false**: synchronous reset<br>**true**: asynchronous reset, every register is reset<br>See [Reset Style](../base/reset_style.md) |
| ResetAll_g      | boolean   | false   | Reset of every register. No effect: this entity resets every register in any case. |
| Tmr_g           | string    | "NONE"  | **"NONE"**: no TMR<br>**"LOCAL"**: local TMR, every register three times with a majority voter, the memory is not triplicated<br>Distributed TMR: see [Selectable TMR](../Tmr.md) |

## Interfaces

### Clock and Reset

| Name | In/Out | Length | Default | Description                                                  |
| :--- | :----- | :----- | ------- | :----------------------------------------------------------- |
| Clk  | in     | 1      | -       | Clock                                                        |
| Rst  | in     | 1      | -       | Reset (high-active, synchronous to _Clk_). Empties the FIFO and clears the internal error-injection latch. |

### Input Data

| Name     | In/Out | Length                  | Default | Description                     |
| :------- | :----- | :---------------------- | ------- | :------------------------------ |
| In_Data  | in     | _Width_g_               | -       | Input data                      |
| In_Valid | in     | 1                       | '1'     | Input valid (AXI-S handshaking) |
| In_Ready | out    | 1                       | N/A     | Input ready (AXI-S handshaking) |
| In_Level | out    | _ceil(log2(Depth_g+1))_ | N/A     | Input-side fill level           |

### Output Data

| Name       | In/Out | Length                  | Default | Description                                                  |
| :--------- | :----- | :---------------------- | ------- | :----------------------------------------------------------- |
| Out_Data   | out    | _Width_g_               | N/A     | Output data (corrected if a single-bit error was detected)   |
| Out_Valid  | out    | 1                       | N/A     | Output valid (AXI-S handshaking)                             |
| Out_Ready  | in     | 1                       | '1'     | Output ready (AXI-S handshaking)                             |
| Out_Level  | out    | _ceil(log2(Depth_g+1))_ | N/A     | Output-side fill level                                       |
| Out_EccSec | out    | 1                       | N/A     | Single error corrected flag. Time-aligned with _Out_Data_.   |
| Out_EccDed | out    | 1                       | N/A     | Double error detected flag. Read data is unreliable. Time-aligned with _Out_Data_. |

### Status

| Name     | In/Out | Length | Default | Description          |
| :------- | :----- | :----- | ------- | :------------------- |
| Full     | out    | 1      | N/A     | FIFO is full         |
| AlmFull  | out    | 1      | N/A     | FIFO is almost full  |
| Empty    | out    | 1      | N/A     | FIFO is empty        |
| AlmEmpty | out    | 1      | N/A     | FIFO is almost empty |

### Error Injection (optional)

These ports drive the internal [osh_ft_ecc_encode](./osh_ft_ecc_encode.md) instance. Leave them unconnected
for normal operation; see
[Open Logic Fault-Tolerance Principles - Error Injection](./osh_ft_principles.md#error-injection) for the
latched-strobe semantics shared across the _ft_ area.

| Name              | In/Out | Length                                                               | Default | Description                                                  |
| :---------------- | :----- | :------------------------------------------------------------------- | ------- | :----------------------------------------------------------- |
| In_ErrInj_BitFlip | in     | _[eccCodewordWidth](./osh_ft_pkg_ecc.md#ecccodewordwidth)(Width_g)_  | all 0   | Codeword-wide flip pattern. Each '1' bit XORs (flips) the corresponding bit of the stored codeword. Popcount 1 = SEC-correctable, popcount 2 = DED-detectable. |
| In_ErrInj_Valid   | in     | 1                                                                    | '0'     | Strobe that latches _In_ErrInj\_BitFlip_ into the encoder's pending-injection register. The latched pattern is applied to the next accepted input beat. |

## Detailed Description

### Architecture

![osh_ft_fifo_sync architecture](./fifo/olo_ft_fifo_sync_arch.drawio.png)

The entity is composed of three Open Logic entities:

1. [osh_ft_ecc_encode](./osh_ft_ecc_encode.md) encodes each accepted input beat into a SECDED codeword.
2. [osh_base_fifo_sync](../base/osh_base_fifo_sync.md) stores the codeword (entity configured with a
   codeword-wide word). All levels and status flags come directly from it.
3. [osh_ft_ecc_decode](./osh_ft_ecc_decode.md) decodes and corrects each beat on the read side and drives
   _Out_EccSec_ / _Out_EccDed_ time-aligned with _Out_Data_.

The codeword is protected end-to-end while it is inside the FIFO: encoding happens before, and decoding after,
all storage elements.

See [osh_base_fifo_sync](../base/osh_base_fifo_sync.md) for detailed FIFO behavior.

Note that the ECC FIFOs deliberately come **without a scrubber**, unlike the ECC RAMs
([osh_ft_ram_sp_scrub](./osh_ft_ram_sp_scrub.md), [osh_ft_ram_sdp_scrub](./osh_ft_ram_sdp_scrub.md)).
A FIFO does not store data permanently, so as long as it is drained regularly, errors do not accumulate
in a word over time and there is nothing for a background scrubber to repair.

### Combinational ECC Encoder and Decoder

Both codecs are instantiated with `Pipeline_g = 0`. The datapath to and from the internal FIFO is
therefore combinational, and the _ft_ entity behaves exactly like its
[osh_base_fifo_sync](../base/osh_base_fifo_sync.md) counterpart.

The ECC decode lies between the RAM output and the output ports and is the critical path of the entity.
Where it limits the clock frequency, use
[osh_base_fifo_sync](../base/osh_base_fifo_sync.md) directly and place registered
[osh_ft_ecc_encode](./osh_ft_ecc_encode.md) / [osh_ft_ecc_decode](./osh_ft_ecc_decode.md) instances
around it in the surrounding design. The levels and status flags of the base FIFO then do not account for
the beats held in the codec pipelines.

### ECC Overhead, Error Injection and Status Flags

See the corresponding sections in
[Open Logic Fault-Tolerance Principles](./osh_ft_principles.md):

- [ECC Overhead](./osh_ft_principles.md#ecc-overhead) - internal storage width vs. data width
- [Error Injection](./osh_ft_principles.md#error-injection) - semantics of _In_ErrInj\_BitFlip_ / _In_ErrInj\_Valid_
- [Error Status Flags](./osh_ft_principles.md#error-status-flags) - meaning of _Out_EccSec_ / _Out_EccDed_

### Constraints

See
[Open Logic Fault-Tolerance Principles - Constraints That Apply Across the Area](./osh_ft_principles.md#constraints-that-apply-across-the-area)
for the constraints that apply across the _ft_ area. No additional `osh_ft_fifo_sync`-specific constraints
apply.
