<img src="../Logo.png" alt="Logo" width="400">

# osh_base_arb_prio

[Back to **Entity List**](../EntityList.md)

## Source Code

VHDL Source: [osh_base_arb_prio_core](../../src/base/vhdl/osh_base_arb_prio_core.vhd)

## Description

This entity implements a priority arbiter. The left-most bit (highest bit) of the request vector that was asserted is
granted (i.e. asserted in the grant  vector). The arbiter is implemented using the very logic-and timing-efficient
parallel prefix computation approach.

The arbiter can be implemented with or without an output registers. The waveform below shows its implementation with
and without output register (_Latency\_g = 0_ resp. 1).

![Waveform](./arb/olo_base_arb_prio_example.png)

## Generics

| Name      | Type     | Default | Description                                                  |
| :-------- | :------- | ------- | :----------------------------------------------------------- |
| Width_g   | positive | -       | Number of requesters (number of bits in _In_Req_ and _Out_Grant_ vectors) |
| Latency_g | natural  | 1       | Number of output registers (0 means combinatorial output)    |
| AsyncReset_g | boolean  | false   | **false**: synchronous reset<br>**true**: asynchronous reset, every register is reset<br>See [Reset Style](./reset_style.md) |
| ResetAll_g | boolean  | false   | Reset of every register. No effect: this entity resets every register in any case. |
| Tmr_g     | string   | "NONE"  | **"NONE"**: no TMR<br>**"LOCAL"**: local TMR, every register three times with a majority voter<br>Distributed TMR: see [Selectable TMR](../Tmr.md) |

## Interfaces

### Control

| Name | In/Out | Length | Default | Description                                     |
| :--- | :----- | :----- | ------- | :---------------------------------------------- |
| Clk  | in     | 1      | -       | Clock                                           |
| Rst  | in     | 1      | -       | Reset input (high-active, synchronous to _Clk_) |

### Input Data

| Name   | In/Out | Length    | Default | Description                                                  |
| :----- | :----- | :-------- | ------- | :----------------------------------------------------------- |
| In_Req | in     | _Width_g_ | -       | Request vector. The highest (left-most) bit has highest priority. |

### Output Data

| Name      | In/Out | Length    | Default | Description         |
| :-------- | :----- | :-------- | ------- | :------------------ |
| Out_Grant | out    | _Width_g_ | N/A     | Grant output signal |

## Architecture

Parallel prefix computation is used to calculate a vector that contains a '1' on the highest-priority bit that was
asserted and on all bits with lower priority. The vector then looks for example like this "0001111". The bit to assert
in the _Grant_ output can then be determined by finding the 0-1 edge inside that vector.

The figure below shows the parallel prefix computation graphically.

![PPC-Algorithm](./arb/olo_base_arb_prio_ppc.png)
