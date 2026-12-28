<img src="../Logo.png" alt="Logo" width="400">

# osh_base_delay_cfg

[Back to **Entity List**](../EntityList.md)

## Source Code

VHDL Source: [osh_base_delay_cfg_core](../../src/base/vhdl/osh_base_delay_cfg_core.vhd)

## Description

This component is an efficient implementation for runtime configurable delay chains. It uses FPGA memory resources
(Block-RAM) for implementing the delays (instead of many FFs). The last delay stage is always implemented in FFs to
ensure good timing (RAM outputs are usually slow).

For general usage of the _osh_base_delay_cfg_ entity, the same considerations as for
[osh_base_delay](./osh_base_delay.md) apply. Refer to this documentation for details on the input and output signaling.

Note that any changes of the delay are reflected at the output (_Out_Data_) within less than 5 samples / data-beats.
During those 5 samples, the content of (_Out_Data_) is undefined. This is illustrated in the figure below.

![DelayChange](./misc/olo_base_delay_cfg.png)

## Generics

| Name          | Type     | Default | Description                                                  |
| :------------ | :------- | ------- | :----------------------------------------------------------- |
| Width_g       | positive | -       | Data width                                                   |
| MaxDelay_g    | positive | 256     | Maximum delay in samples / data-beats                        |
| SupportZero_g | boolean  | false   | Selects if zero-delay pass-through (_Delay_=0) is supported or not.<br />Supporting zero-delay pass-through adds a combinatorial path directly from the input to the output which is suboptimal for timing performance. Hence this generic should be set to _false_ unless there is a real need for zero-delay pass-through. |
| RamBehavior_g | string   | "RBW"   | "RBW" = read-before-write, "WBR" = write-before-read<br/>For details refer to the description in [osh_base_ram_sdp](./osh_base_ram_sdp.md). |
| RamStyle_g    | string   | "auto"  | Through this generic, the exact resource to use for implementation can be controlled. This generic is applied to the attributes _ram_style_ and _ramstyle_ which vendors offer to control RAM implementation.<br>For details refer to the description in [osh_base_ram_sdp](./osh_base_ram_sdp.md). |
| Tmr_g         | string   | "NONE"  | **"NONE"**: no TMR<br>**"LOCAL"**: local TMR, every register three times with a majority voter, the memory is not triplicated<br>Distributed TMR: see [Selectable TMR](../Tmr.md) |

## Interfaces

### Control

| Name  | In/Out | Length                   | Default | Description                                     |
| :---- | :----- | :----------------------- | ------- | :---------------------------------------------- |
| Clk   | in     | 1                        | -       | Clock                                           |
| Rst   | in     | 1                        | -       | Reset input (high-active, synchronous to _Clk_) |
| Delay | in     | log2ceil(_MaxDelay_g_+1) | -       | Delay in data-beats / samples.                  |

### Input Data

| Name     | In/Out | Length    | Default | Description                                  |
| :------- | :----- | :-------- | ------- | :------------------------------------------- |
| In_Data  | in     | _Width_g_ | -       | Input data                                   |
| In_Valid | in     | 1         | '1'     | AXI4-Stream handshaking signal for _In_Data_ |

### Output Data

| Name     | In/Out | Length    | Default | Description                                    |
| :------- | :----- | :-------- | ------- | :--------------------------------------------- |
| Out_Data | out    | _Width_g_ | N/A     | Output data (valid as indicated by _In_Valid_) |

## Architecture

The architecture of the entity is simple, not detailed description is required.
