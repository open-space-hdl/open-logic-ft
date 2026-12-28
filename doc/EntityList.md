<img src="./Logo.png" alt="Logo" width="400">

[Back to **Readme**](../Readme.md)

# Entity List

Note that components are split into categories.

Every synthesizable entity offers local and distributed triple modular redundancy (TMR), see
[Selectable TMR](./Tmr.md).

## Table of Contents

- [Entity List](#entity-list)
  - [Table of Contents](#table-of-contents)
  - [base](#base)
    - [Packages (osh\_base\_pkg\_\<...\>)](#packages-osh_base_pkg_)
    - [Clock Crossings (_osh\_base\_cc_\<...\>\_)](#clock-crossings-osh_base_cc_)
    - [RAM Implementations (osh\_base\_ram\_\<...\>)](#ram-implementations-osh_base_ram_)
    - [FIFO Implementations (osh\_base\_fifo\_\<...\>)](#fifo-implementations-osh_base_fifo_)
    - [Width Conversions (osh\_base\_wconv\_\<...\>)](#width-conversions-osh_base_wconv_)
    - [Arbiters (osh\_base\_arb\_\<...\>)](#arbiters-osh_base_arb_)
    - [TDM (osh\_base\_tdm\_\<...\>)](#tdm-osh_base_tdm_)
    - [Timing Related Entities](#timing-related-entities)
    - [Miscellaneous](#miscellaneous)
  - [axi](#axi)
  - [intf](#intf)
  - [fix](#fix)
    - [Packages](#packages)
    - [Testbench Utilities](#testbench-utilities)
    - [Design Utilities](#design-utilities)
    - [Basic Operations](#basic-operations)
    - [Simple Mathematics](#simple-mathematics)
    - [Mixers](#mixers)
    - [CORDIC](#cordic)
    - [CIC Filters](#cic-filters)
    - [FIR Filters](#fir-filters)
    - [Function Approximations](#function-approximations)
    - [Miscellaneous](#miscellaneous-1)
  - [ft](#ft)
    - [Packages (osh\_ft\_pkg\_\<...\>)](#packages-osh_ft_pkg_)
    - [ECC Codec (osh\_ft\_ecc\_\<...\>)](#ecc-codec-osh_ft_ecc_)
    - [RAM Implementations (osh\_ft\_ram\_\<...\>)](#ram-implementations-osh_ft_ram_)
    - [FIFO Implementations (osh\_ft\_fifo\_\<...\>)](#fifo-implementations-osh_ft_fifo_)
    - [Timing Related Entities (ft)](#timing-related-entities-ft)
    - [AXI Interfaces (osh\_ft\_axi\_\<...\>)](#axi-interfaces-osh_ft_axi_)
    - [Monitoring (osh\_ft\_ecc\_monitor\<...\>)](#monitoring-osh_ft_ecc_monitor)
    - [Reset Control (osh\_ft\_reset\_ctrl\<...\>)](#reset-control-osh_ft_reset_ctrl)
    - [Private Entities](#private-entities)

## base

This area contains all base functionality that is required in most FPGA designs.

Several entities of the areas _base_, _axi_, _intf_ and _ft_ offer an asynchronous reset and the reset of all registers
as options, see [Reset Style](./base/reset_style.md).

### Packages (osh_base_pkg_\<...\>)

Packages with type declarations and functions used in _Open Logic_ internally or on its interfaces.

| Package                                                    | Description                                                  |
| ---------------------------------------------------------- | ------------------------------------------------------------ |
| [osh_base_pkg_array](./base/osh_base_pkg_array.md)         | Array type definitions (e.g. arrays of _std_logic_vector_)   |
| [osh_base_pkg_math](./base/osh_base_pkg_math.md)           | Mathematic functions (e.g. _log2_)                           |
| [osh_base_pkg_logic](./base/osh_base_pkg_logic.md)         | Mathematic functions (e.g. _binaryToGray_)                   |
| [osh_base_pkg_string](./base/osh_base_pkg_string.md)       | String functions (e.g. _toLower_)                            |
| [osh_base_pkg_crc](./base/osh_base_pkg_crc.md)             | Crc Settings definitions (e.g. _Crc8_DvbS2_c_)               |
| [osh_base_pkg_gf](./base/osh_base_pkg_gf.md)               | Galois field GF(2^m) arithmetic and Reed-Solomon code tables (e.g. _gfMult_) |
| [osh_base_pkg_tmr](./base/osh_base_pkg_tmr.md)             | Types of the TMR modes and majority voters (e.g. _tmrVote_) |
| [osh_base_pkg_attribute](./base/osh_base_pkg_attribute.md) | Definition of synthesis attributes for different tools. **For internal use within Open Logic only** |

### Clock Crossings (_osh_base_cc_\<...\>_)

Clock crossings are a key topic and they all follow the same
[clock crossing principles](./base/clock_crossing_principles.md).

A selection table summarizing the pros and cons of all the different clock crossings is also provided in
[clock crossing principles](./base/clock_crossing_principles.md). If unsure which entity to select, refer to this table.

| Entity                                                   | Description                                                  |
| -------------------------------------------------------- | ------------------------------------------------------------ |
| [osh_base_cc_reset](./base/osh_base_cc_reset.md)         | Synchronization of resets between two clock domains (bi-directional) |
| [osh_base_cc_bits](./base/osh_base_cc_bits.md)           | Transfer a group of individual single bit signals from one clock domain to another clock domain |
| [osh_base_cc_pulse](./base/osh_base_cc_pulse.md)         | Transfer single-cycle pulses from one clock domain to another clock domain |
| [osh_base_cc_simple](./base/osh_base_cc_simple.md)       | Transfer selectively valid data from one clock domain to another clock domain (data/valid pair) |
| [osh_base_cc_status](./base/osh_base_cc_status.md)       | Transfer status and configuration information from one clock domain to another clock domain. The update rate is relatively low but consistency is guaranteed |
| [osh_base_cc_n2xn](./base/osh_base_cc_n2xn.md)           | Transfer data from a slower clock to a faster phase aligned clock (output clock frequency is an exact integer multiple of the input clock frequency and the clocks are phase aligned). |
| [osh_base_cc_xn2n](./base/osh_base_cc_xn2n.md)           | Transfer data from a faster clock to a slower phase aligned clock (input clock frequency is an exact integer multiple of the output clock frequency and the clocks are phase aligned). |
| [osh_base_cc_handshake](./base/osh_base_cc_handshake.md) | Transfer data from one clock domain to another clock domain using the standard _Valid/Ready_ handshaking.<br />For technologies with distributed RAM (LUT can be used as small RAM), [osh_base_fifo_async](./base/osh_base_fifo_async.md) in most cases is preferred over this entity. |
| [osh_base_fifo_async](./base/osh_base_fifo_async.md)     | Asynchronous FIFO (separate write and read clocks)<br />This is not a pure clock-crossing entity but it can be used as such. |

### RAM Implementations (osh_base_ram_\<...\>)

| Entity                                         | Description          |
| ---------------------------------------------- | -------------------- |
| [osh_base_ram_sp](./base/osh_base_ram_sp.md)   | Single port RAM      |
| [osh_base_ram_sdp](./base/osh_base_ram_sdp.md) | Simple dual-port RAM |
| [osh_base_ram_tdp](./base/osh_base_ram_tdp.md) | True dual-port RAM   |

### FIFO Implementations (osh_base_fifo_\<...\>)

| Entity                                                 | Description                                                  |
| ------------------------------------------------------ | ------------------------------------------------------------ |
| [osh_base_fifo_sync](./base/osh_base_fifo_sync.md)     | Synchronous FIFO (single clock)                              |
| [osh_base_fifo_async](./base/osh_base_fifo_async.md)   | Asynchronous FIFO (separate write and read clocks)           |
| [osh_base_fifo_packet](./base/osh_base_fifo_packet.md) | Packet FIFO (store and forward) with the ability to drop packets on the write side and skip or repeat packets on the read side |

### Width Conversions (osh_base_wconv_\<...\>)

| Entity                                               | Description                                                  |
| ---------------------------------------------------- | ------------------------------------------------------------ |
| [osh_base_wconv_n2xn](./base/osh_base_wconv_n2xn.md) | Increase word width by an integer factor (_OutWidth = InWidth x N_)<br />Convert from TDM to parallel (see [Conventions](./Conventions.md)) |
| [osh_base_wconv_xn2n](./base/osh_base_wconv_xn2n.md) | Decrease word width by an integer factor (_OutWidth = InWidth / N_)<br />Convert from parallel to TDM (see [Conventions](./Conventions.md)) |
| [osh_base_wconv_n2m](./base/osh_base_wconv_n2m.md)  | Arbitrary word width converter  |

### Arbiters (osh_base_arb_\<...\>)

| Entity                                           | Description                                                  |
| ------------------------------------------------ | ------------------------------------------------------------ |
| [osh_base_arb_prio](./base/osh_base_arb_prio.md) | Priority arbiter - Always selects the highest priority requester with a pending request. |
| [osh_base_arb_rr](./base/osh_base_arb_rr.md)     | Round robin arbiter - iterate through all requesters with a pending request. |
| [osh_base_arb_wrr](./base/osh_base_arb_wrr.md)   | Weighted Round robin arbiter - iterate through all requesters based on assigned weights with a pending request. |

### TDM (osh_base_tdm_\<...\>)

See [Conventions](./Conventions.md) for a description about TDM (time-division-multiplexing).

| Entity                                               | Description                                                  |
| ---------------------------------------------------- | ------------------------------------------------------------ |
| [osh_base_tdm_mux](./base/osh_base_tdm_mux.md)       | Select one specific channel from a TDM signal.               |
| [osh_base_wconv_n2xn](./base/osh_base_wconv_n2xn.md) | Convert from TDM to parallel (see [Conventions](./Conventions.md))<br />This is not a pure TDM entity but it can be used for TDM purposes. |
| [osh_base_wconv_xn2n](./base/osh_base_wconv_xn2n.md) | Convert from parallel to TDM (see [Conventions](./Conventions.md))<br />This is not a pure TDM entity but it can be used for TDM purposes. |

### Timing Related Entities

| Entity                                                       | Description                                                  |
| ------------------------------------------------------------ | ------------------------------------------------------------ |
| [osh_base_delay](./base/osh_base_delay.md)                   | Fixed duration delay (fixed number of data-beats)            |
| [osh_base_delay_cfg](./base/osh_base_delay_cfg.md)           | Configurable duration delay (runtime configurable number of data-beats) |
| [osh_base_strobe_gen](./base/osh_base_strobe_gen.md)         | Strobe generator. Generate pulses at a fixed frequency       |
| [osh_base_strobe_div](./base/osh_base_strobe_div.md)         | Strobe divider. Only forward every N'th pulse (divide event frequency). <br />Can also be used to convert single-cycle pulses to acknowledged events (pulse stays active until acknowledged). |
| [osh_base_rate_limit](./base/osh_base_rate_limit.md) | Rate limiter for AXI4-Stream interfaces - limits the data rate to a specified maximum value. |
| [osh_base_latency_comp](./base/osh_base_latency_comp.md) | Latency compensator for AXI4-Stream interfaces - delays data bypassing a processing element to compensate for the latency |

### Miscellaneous

| Entity                                                       | Description                                                  |
| ------------------------------------------------------------ | ------------------------------------------------------------ |
| [osh_base_pl_stage](./base/osh_base_pl_stage.md)             | Implements one or more pipeline stages (register stages) - with or without support for backpressure (Ready) |
| [osh_base_dyn_sft](./base/osh_base_dyn_sft.md)               | Dynamic barrel shifter (number of bits to shift is configurable per sample at runtime) |
| [osh_base_prbs](./base/osh_base_prbs.md)                     | PRBS (pseudo random binary sequence) generator based on linear feedback shift register (LFSR) implementation. |
| [osh_base_reset_gen](./base/osh_base_reset_gen.md)           | Reset generator - Generates reset pulses of specified duration after configuration and upon request |
| [osh_base_cam](./base/osh_base_cam.md)                       | Content addressable memory                                   |
| [osh_base_flowctrl_handler](./base/osh_base_flowctrl_handler.md) | Implements full flow-control (including Ready/back-pressure) around processing entities that do not support Ready/back-pressure natively. |
| [osh_base_decode_firstbit](./base/osh_base_decode_firstbit.md) | Implements a first-bit decoder (finds the index of the first bit set in a vector). Allows pipelining for operating on very wide vectors at high clock frequencies. |
| [osh_base_crc](./base/osh_base_crc.md) | CRC calculation engine |
| [osh_base_crc_append](./base/osh_base_crc_append.md) | Append CRC to AXI4-Stream packets |
| [osh_base_crc_check](./base/osh_base_crc_check.md) | Check CRC of AXI4-Stream packets and drop invalid packets |
| [osh_base_chunker](./base/osh_base_chunker.md) | Split AXI4-Stream packets into chunks of a fixed number of beats (no padding, end of the input packet marked) |
| [osh_base_stream_join](./base/osh_base_stream_join.md) | Pack the valid bytes of an AXI4-Stream: input beats may be partial, the output carries every packet without gaps (e.g. the buffers of a DMA packet) |
| [osh_base_stream_split](./base/osh_base_stream_split.md) | Cut AXI4-Stream packets into segments of a size in bytes given per segment, every segment starting in lane 0 (e.g. DMA buffers of any length) |
| [osh_base_rs_encode](./base/osh_base_rs_encode.md) | Reed-Solomon encoder (any GF(2^m) code, interleaving, shortened blocks, dual basis, e.g. CCSDS 131.0-B-5) |
| [osh_base_rs_decode](./base/osh_base_rs_decode.md) | Reed-Solomon decoder (corrects up to t symbol errors per codeword, status per codeword) |
| [osh_base_sample_hold](./base/osh_base_sample_hold.md) | Sample and hold for bit-vectors. Holds the last sampled value until a new sample is taken. |

## axi

This area contains AXI4 related elements.

| Entity                                                  | Description                                                  |
| ------------------------------------------------------- | ------------------------------------------------------------ |
| [osh_axi_pl_stage](./axi/osh_axi_pl_stage.md)           | Implements a AXI4 pipeline stage, registering all signals of an AXI4 interface.<br />Can be used for AXI4-Lite as well. |
| [osh_axi_lite_slave](./axi/osh_axi_lite_slave.md)       | Interface to attach user register banks and memories to the AXI4-Lite bus. |
| [osh_axi_master_simple](./axi/osh_axi_master_simple.md) | AXI4 master - does execute arbitrarily sized transfer over AXI4. The __simple_ version of the master does only allow access to word-aligned addresses and sizes. |
| [osh_axi_master_full](./axi/osh_axi_master_full.md)     | AXI4 master - Same as [osh_axi_master_simple](./axi/osh_axi_master_simple.md) but does allow access that are not word-aligned (in terms of start address, size or both). |
| [osh_axi_lite_decoder](./axi/osh_axi_lite_decoder.md)   | Minimal AXI4-Lite address decoder connecting one master to several slaves (e.g. register banks) in equally sized address windows. |

**Note:** _Open Logic_ focuses on providing utilities for development of AXI endpoints (masters and slaves).
Apart from the minimal register-access decoder [osh_axi_lite_decoder](./axi/osh_axi_lite_decoder.md), _Open Logic_
does not aim to provide AXI interconnect infrastructure (e.g. crossbars, interconnects, ...). Often the
vendor IPs are used (for tool integration reasons) for these aspects. If you are looking for a pure VHDL implementation
of AXI interconnects, it's suggested that you use one of the following libraries:

- [hdl-modules](https://github.com/hdl-modules)
  - hdl-modules utilizes VHDL-2008 which has limited support in some tools (namely the Standard and Lite versions of
    Quartus Prime)
  - hdl-modules currently does only contain synthesis attributes for AMD (Vivado)
- [SURF](https://github.com/slaclab/surf)
  - SURF currently does only target AMD (Vivado) and Altera (Quartus Prime)

## intf

This area contains components related to interfacing to external components.

| Entity                                               | Description                                                  |
| ---------------------------------------------------- | ------------------------------------------------------------ |
| [osh_intf_sync](./intf/osh_intf_sync.md)             | Double stage synchronizer for external signals.              |
| [osh_intf_i2c_master](./intf/osh_intf_i2c_master.md) | I2C Master - Supports the full standard including arbitration (multi-master I2C) and clock stretching. |
| [osh_intf_spi_master](./intf/osh_intf_spi_master.md) | SPI Master - Supports handling multiple slaves and variable width transactions as well as all clock phases and poloarities and LSB/MSB first. |
| [osh_intf_spi_slave](./intf/osh_intf_spi_slave.md)   | SPI Slave - Supports all clock phases and poloarities and LSB/MSB first. |
| [osh_intf_uart](./intf/osh_intf_uart.md)             | UART                                                         |
| [osh_intf_debounce](./intf/osh_intf_debounce.md)     | Debouncer (for bouncing signals from buttons and switches) - Includes double-stage synchronizers. |
| [osh_intf_clk_meas](./intf/osh_intf_clk_meas.md)     | Measure the frequency of a clock.                            |
| [osh_intf_can](./intf/osh_intf_can.md)               | CAN 2.0B controller - Standard and extended frames, error handling, fault confinement and runtime bit timing (helper _osh_intf_pkg_can_). |

## fix

This area contains fixed point mathematic related functionality.

All fixed point mathematics functions in Open Logic follow a common cent of principles described in
[Open Logic Fixed-Point Principles](./fix/osh_fix_principles.md). Read through this document before using the
components.

### Packages

Below packages contain basic definitions like number format types etc.

| Entity                                           | Description                                                  |
| ------------------------------------------------ | ------------------------------------------------------------ |
| [en_cl_fix_pkg](../3rdParty/en_cl_fix/README.md) | 3rd Party Package for fixed-point mathematics. <br> Original source [Enclustra GitHub](https://github.com/enclustra/en_cl_fix) |
| [osh_fix_pkg](./fix/osh_fix_pkg.md)              | Package with various Open Logic specific definitions (e.g. common options of string-type generics) |

### Testbench Utilities

| Entity                                              | Description                                                  |
| --------------------------------------------------- | ------------------------------------------------------------ |
| [osh_fix_sim_stimuli](./fix/osh_fix_sim_stimuli.md) | Read co-simulation file generated by Python and apply its content to the DUT in a HDL simulation. |
| [osh_fix_sim_checker](./fix/osh_fix_sim_checker.md) | Read co-simulation file generated by Python and check outputs of the DUT in a HDL simulation against it. |

### Design Utilities

| Python File                                         | Description                                                  |
| --------------------------------------------------- | ------------------------------------------------------------ |
| [olo_fix_lin_approx](./fix/olo_fix_lin_approx.md)   | Bit-true model and code generator for linear function approximations (see [osh_fix_lin_approx_calc](./fix/osh_fix_lin_approx_calc.md)). |
| [olo_fix_pkg_writer](./fix/olo_fix_pkg_writer.md)   | Generate HDL (VHDL or Verilog) package with all number formats defined in Python. |
| [olo_fix_cosim](./fix/olo_fix_cosim.md)                 | Python utilities for co-simulation with HDL simulators. Generate co-simulation files that can be read by [osh_fix_sim_stimuli](./fix/osh_fix_sim_stimuli.md) and [osh_fix_sim_checker](./fix/osh_fix_sim_checker.md) in HDL simulations. |

### Basic Operations

| Entity                                          | Description                                                  |
| ----------------------------------------------- | ------------------------------------------------------------ |
| [osh_fix_round](./fix/osh_fix_round.md)         | Rounding to a number format with less fractional bits.<br>Instead of this component, the _cl_fix_round()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_saturate](./fix/osh_fix_saturate.md)   | Saturate to a number format with less integer bits<br>Instead of this component, the _cl_fix_saturate()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_resize](./fix/osh_fix_resize.md)       | Resize to a different number format. <br>Instead of this component, the _cl_fix_resize()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_from_real](./fix/osh_fix_from_real.md) | Convert real number to fixed-point representation - for synthesis. <br>Instead of this component, the _cl_fix_from_real()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_sim_from_real](./fix/osh_fix_sim_from_real.md) | Convert real number to fixed-point representation - for simulations. <br>Instead of this component, the _cl_fix_from_real()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_to_real](./fix/osh_fix_to_real.md)     | Convert fixed-point number to real representation. <br>Instead of this component, the _cl_fix_to_real()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_add](./fix/osh_fix_add.md)             | Add two fixed point numbers. <br>Instead of this component, the _cl_fix_add()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_sub](./fix/osh_fix_sub.md)             | Subtract two fixed point numbers. <br>Instead of this component, the _cl_fix_sub()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_addsub](./fix/osh_fix_addsub.md)       | Selectively add or subtract two fixed point numbers. <br>Instead of this component, the _cl_fix_addsub()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_mult](./fix/osh_fix_mult.md)           | Multiply two fixed point numbers. <br>Instead of this component, the _cl_fix_mult()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_neg](./fix/osh_fix_neg.md)             | Negate a fixed point number. <br>Instead of this component, the _cl_fix_neg()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_abs](./fix/osh_fix_abs.md)             | Get the absolute value of a fixed point number. <br>Instead of this component, the _cl_fix_abs()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |
| [osh_fix_compare](./fix/osh_fix_compare.md)     | Compare two fixed point numbers. <br>Instead of this component, the _cl_fix_compare()_ function from _en_cl_fix_pkg_ can be used alternatively (for usage from VHDL) |

**Note:** For basic fixed point functionality either components from _Open Logic_ of functions from _en_cl_fix_pkg_ can
be used. For deciding which option to use, the following considerations shall be taken into account:

- Functions cannot be called from Verilog - hence _Open Logic_ components are the only option for Verilog
- _Open Logic_ components include pipeline register stages - for fast clock speeds, this can lead to more readable code
- _en_cl_fix_pkg_ functions allow packing several steps into one process, which can lead to more compact code

### Simple Mathematics

| Entity                                                | Description                                                  |
| ----------------------------------------------------- | ------------------------------------------------------------ |
| [osh_fix_limit](./fix/osh_fix_limit.md)               | Limit a value between an upper and a lower bound             |
| [osh_fix_bin_div](./fix/osh_fix_bin_div.md)           | Binary division of two fixed point numbers                   |
| [osh_fix_cplx_addsub](./fix/osh_fix_cplx_addsub.md)   | Add or Subtract two complex fixed point numbers.                         |
| [osh_fix_cplx_mult](./fix/osh_fix_cplx_mult.md)       | Multiply two complex fixed point numbers. <br> Supports a mixer mode (complex-to-complex) |
| [osh_fix_madd](./fix/osh_fix_madd.md)                 | Multiply-accumulate (MAC) operation on fixed point numbers. <br> Aimed to be used to build MACC chains (e.g. for FIR filters)|

### Mixers

| Entity                                                | Description                                                  |
| ----------------------------------------------------- | ------------------------------------------------------------ |
| [osh_fix_cplx_mult](./fix/osh_fix_cplx_mult.md)       | Can be used as complex-to-complex mixer in MIX mode |
| [osh_fix_mix_r2c](./fix/osh_fix_mix_r2c.md)           | Real to complex mixer. Mixes a real signal with a complex local oscillator |
| [osh_fix_mix_c2r](./fix/osh_fix_mix_c2r.md)           | Complex to real mixer. Mixes a complex signal with a complex local oscillator to produce a real output |

Note: [osh_fix_dds](./fix/osh_fix_dds.md) can be used to generate the local oscillator signals for the mixers.

### CORDIC

| Entity                                              | Description                                                  |
| --------------------------------------------------- | ------------------------------------------------------------ |
| [osh_fix_cordic_vect](./fix/osh_fix_cordic_vect.md) | CORDIC vectoring mode - cartesian to polar conversion |
| [osh_fix_cordic_rot](./fix/osh_fix_cordic_rot.md)   | CORDIC rotating mode - polar to cartesian conversion |

### CIC Filters

| Entity                                                      | Description                                                                                                        |
| ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| [osh_fix_cic_dec_tdm](./fix/osh_fix_cic_dec_tdm.md)         | CIC decimator (TDM input, TDM output), single- or multi-channel, ratio fixed or runtime configurable               |
| [osh_fix_cic_dec_par_tdm](./fix/osh_fix_cic_dec_par_tdm.md) | CIC decimator (parallel input, TDM output), single- or multi-channel, ratio fixed or runtime configurable          |
| [osh_fix_cic_intp_tdm_par](./fix/osh_fix_cic_intp_tdm_par.md) | CIC interpolator (TDM input, parallel output), single- or multi-channel, ratio fixed or runtime configurable |

For single-channel systems, use [osh_fix_cic_intp_tdm_par](./fix/osh_fix_cic_intp_tdm_par.md) with just one channel
for interpolation or  use [osh_fix_cic_dec_par_tdm](./fix/osh_fix_cic_dec_par_tdm.md) with just one channel for
decimation.

For multi-channel systems with parallel inputs and outputs, use several instances of the single-channel
suggestions above in parallel.

### FIR Filters

Naming convention: _osh_fix_fir\_<dec/int\>\_\<ser/par/semi\>\_ch\<tdm/par\>_

- dec/int: decimating or interpolating FIR filter
- ser/par/semi: Tap processing (serial, parallel or semi-parallel)
- tdm/par: TDM or parallel channel handling on input and output

| Entity                                                      | Description                                                                                                        |
| ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| [osh_fix_fir_dec_ser_chtdm](./fix/osh_fix_fir_dec_ser_chtdm.md) | Decimating FIR filter (TDM channels, serial tap computation), multi-channel only (not usable for single-channel) <br> Runtime-configurable or fixed ratio, tap count and coefficients - Can be used non-decimating (Ratio = 1)  |
| [osh_fix_fir_dec_ser_chpar](./fix/osh_fix_fir_dec_ser_chpar.md) | Decimating FIR filter (parallel channels, serial tap computation), single- or multi-channel (one multiplier per channel) <br> Runtime-configurable or fixed ratio, tap count and coefficients - Can be used non-decimating (Ratio = 1) |
| [osh_fix_fir_dec_par_chtdm](./fix/osh_fix_fir_dec_par_chtdm.md) | Decimating FIR filter (TDM channels, fully parallel tap computation with one multiplier per tap), single- or multi-channel, one input sample per clock cycle <br> Fixed ratio and tap count, fixed or runtime-configurable coefficients - Can be used non-decimating (Ratio = 1) <br> Optionally exploits coefficient symmetry (one multiplier per pair of taps) |
| [osh_fix_fir_dec_semi_chtdm](./fix/osh_fix_fir_dec_semi_chtdm.md) | Decimating FIR filter (TDM channels, semi-parallel tap computation with a configurable number of chained multipliers), single- or multi-channel <br> Fixed ratio and tap count, fixed or runtime-configurable coefficients - Can be used non-decimating (Ratio = 1) |

### Function Approximations

| Entity                                              | Description                                                                                              |
| --------------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| [osh_fix_lin_approx_calc](./fix/osh_fix_lin_approx_calc.md) | Linear approximation of an arbitrary function (table based). Tables and wrapper entities are generated by [olo_fix_lin_approx](./fix/olo_fix_lin_approx.md). |
| [osh_fix_cordic_rot](./fix/osh_fix_cordic_rot.md)   | CORDIC rotating mode - Can be used to approximate sine/cosine functions |
| [osh_fix_sin](./fix/osh_fix_sin.md)                   | Sine and (optionally) cosine of a phase given in rotations. Based on piecewise linear approximation. |
| [osh_fix_inv](./fix/osh_fix_inv.md)                   | Inversion (1/x) of a fixed point number. Based on shifting and piecewise linear approximation. |
| [osh_fix_sqrt](./fix/osh_fix_sqrt.md)                 | Square root of a fixed point number. Based on shifting and piecewise linear approximation. |
| [osh_fix_log2](./fix/osh_fix_log2.md)                 | Binary logarithm (log2(x)) of a fixed point number. Based on leading zero detection and piecewise linear approximation.<br />Other logarithms (e.g. log10 or dB) can be derived by scaling the result, see [Other Logarithms](./fix/osh_fix_log2.md#other-logarithms). |

### Miscellaneous

| Entity                                              | Description                                                                                              |
| --------------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| [osh_fix_coef_storage](./fix/osh_fix_coef_storage.md) | Fixed-point coefficient storage - ROM or RAM with Coef read port and optional Cfg write/readback port. |
| [osh_fix_sample_hold](./fix/osh_fix_sample_hold.md)   | Sample and hold a fixed point number - output holds the last sampled value until a new sample is taken.  |
| [osh_fix_mov_avg](./fix/osh_fix_mov_avg.md)           | Moving average filter, single- or multi-channel (TDM)                                                    |
| [osh_fix_lin_approx_calc](./fix/osh_fix_lin_approx_calc.md) | Linear approximation of an arbitrary function (table based). Tables and wrapper entities are generated by [olo_fix_lin_approx](./fix/olo_fix_lin_approx.md). |
| [osh_fix_dds](./fix/osh_fix_dds.md)                   | Direct digital synthesizer (DDS) with complex output (sine and cosine), single- or multi-channel (TDM) |

## ft

This area contains fault-tolerant entities for use in radiation-sensitive environments (e.g. space or avionics).
All RAM entities use SECDED (Single Error Correction, Double Error Detection).

> [!NOTE]
> _ft_ entities protect only RAM storage contents (by ECC). All regular logic (LUTs and flip-flops, including control
> logic, counters and pipeline registers) needs **TMR (Triple Modular Redundancy)**: either the one of the entity
> (see [Selectable TMR](./Tmr.md)) or the one of the synthesis tool. Without TMR, upsets in this logic are not covered.
> See [Protection Scope](./ft/osh_ft_principles.md#protection-scope) for details.

The cross-cutting concepts (codeword layout, ECC overhead, error injection semantics, status flags, ECC pipeline,
common constraints) are described once in
[Open Logic Fault-Tolerance Principles](./ft/osh_ft_principles.md) and referenced from the per-entity docs.

### Packages (osh_ft_pkg_\<...\>)

| Package                                       | Description                                                  |
| --------------------------------------------- | ------------------------------------------------------------ |
| [osh_ft_pkg_ecc](./ft/osh_ft_pkg_ecc.md)      | SECDED Hamming code functions for ECC-protected memories. |

### ECC Codec (osh_ft_ecc_\<...\>)

| Entity                                          | Description                                                  |
| ----------------------------------------------- | ------------------------------------------------------------ |
| [osh_ft_ecc_encode](./ft/osh_ft_ecc_encode.md)  | SECDED encoder with AXI4-Stream handshake, optional pipeline, and codeword-wide bit-flip injection |
| [osh_ft_ecc_decode](./ft/osh_ft_ecc_decode.md)  | SECDED decoder with AXI4-Stream handshake and optional distributed pipeline |

### RAM Implementations (osh_ft_ram_\<...\>)

The ECC-protected counterparts of the [osh_base_ram_\<...\>](#ram-implementations-osh_base_ram_)
entities. The _scrub_ variants additionally repair single-bit errors in the background and have no
base counterpart.

| Entity                                   | Description                                                  |
| ---------------------------------------- | ------------------------------------------------------------ |
| [osh_ft_ram_sp](./ft/osh_ft_ram_sp.md)   | ECC-protected single port RAM                                |
| [osh_ft_ram_sp_scrub](./ft/osh_ft_ram_sp_scrub.md)   | ECC-protected single-port RAM with an opportunistic background memory scrubber |
| [osh_ft_ram_sdp](./ft/osh_ft_ram_sdp.md) | ECC-protected simple dual port RAM                           |
| [osh_ft_ram_sdp_scrub](./ft/osh_ft_ram_sdp_scrub.md) | ECC-protected simple dual-port RAM with an opportunistic background memory scrubber |
| [osh_ft_ram_tdp](./ft/osh_ft_ram_tdp.md) | ECC-protected true dual-port RAM                             |

### FIFO Implementations (osh_ft_fifo_\<...\>)

The ECC-protected counterparts of the [osh_base_fifo_\<...\>](#fifo-implementations-osh_base_fifo_)
entities.

| Entity                                               | Description                                                  |
| ---------------------------------------------------- | ------------------------------------------------------------ |
| [osh_ft_fifo_sync](./ft/osh_ft_fifo_sync.md)         | ECC-protected synchronous FIFO (single clock)               |
| [osh_ft_fifo_async](./ft/osh_ft_fifo_async.md)       | ECC-protected asynchronous FIFO (separate write and read clocks) |
| [osh_ft_fifo_packet](./ft/osh_ft_fifo_packet.md)     | ECC-protected packet FIFO (store and forward) with the ability to drop packets on the write side and skip or repeat packets on the read side |

### Timing Related Entities (ft)

| Entity                                             | Description                                                  |
| -------------------------------------------------- | ------------------------------------------------------------ |
| [osh_ft_delay](./ft/osh_ft_delay.md)               | ECC-protected fixed duration delay (fixed number of data-beats) |
| [osh_ft_delay_cfg](./ft/osh_ft_delay_cfg.md)       | ECC-protected configurable duration delay (runtime configurable number of data-beats) |

### AXI Interfaces (osh_ft_axi_\<...\>)

| Entity                                                             | Description                                                  |
| ------------------------------------------------------------------ | ------------------------------------------------------------ |
| [osh_ft_axi_master_simple](./ft/osh_ft_axi_master_simple.md)       | ECC-protected AXI4 master (simple interface, aligned transfers) |
| [osh_ft_axi_master_full](./ft/osh_ft_axi_master_full.md)           | ECC-protected AXI4 master with unaligned-access support and width conversion |

### Monitoring (osh_ft_ecc_monitor\<...\>)

| Entity                                                             | Description                                                  |
| ------------------------------------------------------------------ | ------------------------------------------------------------ |
| [osh_ft_ecc_monitor](./ft/osh_ft_ecc_monitor.md)                   | EDAC monitor: per-channel saturating SEC/DED counters with sticky DED flags and a read-and-clear port |
| [osh_ft_ecc_monitor_axi](./ft/osh_ft_ecc_monitor_axi.md)           | EDAC monitor with AXI4-Lite register interface and interrupt output |

### Reset Control (osh_ft_reset_ctrl\<...\>)

| Entity                                                             | Description                                                  |
| ------------------------------------------------------------------ | ------------------------------------------------------------ |
| [osh_ft_reset_ctrl_axi](./ft/osh_ft_reset_ctrl_axi.md)             | Commanded reset pulse with AXI4-Lite register interface; a 32-bit key protects the command against stray and corrupted writes |

### Private Entities

Internal building blocks instantiated by other ft entities. They are documented for reference but not
intended for direct end-user instantiation.

| Entity                                                           | Description                                                  |
| ---------------------------------------------------------------- | ------------------------------------------------------------ |
| [osh_ft_private_scrubber](./ft/osh_ft_private_scrubber.md)       | Opportunistic memory-scrub engine (FSM and user/scrub arbitration) shared by the two scrub RAM wrappers |
| [osh_ft_private_fifo_stream](./ft/osh_ft_private_fifo_stream.md) | ECC-protected FIFO with stream interfaces only and an optional decoder pipeline, data buffer of the ft AXI masters |
