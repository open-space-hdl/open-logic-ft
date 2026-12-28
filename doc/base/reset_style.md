<img src="../Logo.png" alt="Logo" width="400">

# Reset Style

[Back to **Entity List**](../EntityList.md)

## Overview

ASIC flows and flash- or antifuse-based FPGAs usually require asynchronous resets, SRAM-based FPGA flows prefer
synchronous resets. A design uses one style for all of its registers, which avoids mixed reset trees.

The entities listed below support both through two generics. Both default to _false_, which is the behavior described in
[Conventions](../Conventions.md): synchronous reset of the registers that hold state.

| Generic      | Type    | Default | Effect                                                                                       |
| :----------- | :------ | :------ | :------------------------------------------------------------------------------------------- |
| AsyncReset_g | boolean | false   | **false**: synchronous reset<br>**true**: asynchronous reset of every register               |
| ResetAll_g   | boolean | false   | **false**: only registers that hold state are reset<br>**true**: every register is reset     |

Entities that instantiate other entities of this list pass the generics on. With local or distributed TMR, these
entities reset every register in both styles, see [Selectable TMR](../Tmr.md).

| Area | Entities                                                                                                     |
| :--- | :----------------------------------------------------------------------------------------------------------- |
| base | [osh_base_fifo_sync](./osh_base_fifo_sync.md), [osh_base_ram_sp](./osh_base_ram_sp.md), [osh_base_ram_sdp](./osh_base_ram_sdp.md), [osh_base_pl_stage](./osh_base_pl_stage.md), [osh_base_arb_prio](./osh_base_arb_prio.md), [osh_base_strobe_gen](./osh_base_strobe_gen.md), [osh_base_strobe_div](./osh_base_strobe_div.md), [osh_base_crc](./osh_base_crc.md) |
| axi  | [osh_axi_lite_slave](../axi/osh_axi_lite_slave.md)                                                           |
| intf | [osh_intf_sync](../intf/osh_intf_sync.md)                                                                    |
| ft   | [osh_ft_fifo_sync](../ft/osh_ft_fifo_sync.md), [osh_ft_ram_sp](../ft/osh_ft_ram_sp.md), [osh_ft_ram_sp_scrub](../ft/osh_ft_ram_sp_scrub.md), [osh_ft_ecc_encode](../ft/osh_ft_ecc_encode.md), [osh_ft_ecc_decode](../ft/osh_ft_ecc_decode.md), [osh_ft_ecc_monitor](../ft/osh_ft_ecc_monitor.md) |

[osh_base_reset_gen](./osh_base_reset_gen.md) has no such generics: its generic _AsyncResetOutput_g_ selects the reset
style of its output.

## Asynchronous Reset (AsyncReset_g)

With _AsyncReset_g_ = false (default), all registers are reset synchronously to the clock, as everywhere in _Open
Logic_. The reset input may then be driven by logic, for example to flush a FIFO.

With _AsyncReset_g_ = true, the reset acts on the registers without a clock edge, and every register is reset (as with
_ResetAll_g_ = true), so that no register uses the reset as a clock enable. This applies to every reset input of the
entity (also _Rd_Rst_ of [osh_base_ram_sdp](./osh_base_ram_sdp.md)). The reset input must then fulfill the usual
conditions of an asynchronous reset:

- It is free of glitches: drive it from a register or from a reset generator, never from combinational logic. To
  flush a FIFO, generate the flush reset in a register.
- It is released synchronously to the clock of the entity, so that the recovery and removal times of the registers
  are met. [osh_base_reset_gen](./osh_base_reset_gen.md) with _AsyncResetOutput_g_ = true asserts its output
  asynchronously and releases it synchronously.

The clock-to-output behavior is the same in both styles, only the reset is asynchronous.

Synthesis with Vivado 2022.1 (UltraScale+) and Synplify Pro of Libero SoC 2025.2 (PolarFire) used the asynchronous reset
input of the flip-flops with _AsyncReset_g_ = true and a synchronous reset otherwise. This was checked with the entities
of the tag `4.8.0-ft.4`, before the prefix _osh_ and the TMR modes were introduced.

## Reset of all Registers (ResetAll_g)

By default, _Open Logic_ resets only the registers that hold state (state machines, counters, valid flags). Data and
pipeline registers keep their value during reset, which keeps the fanout of the reset low.

With _ResetAll_g_ = true, every register is reset; data registers are reset to zero. In entities that already reset all
of their registers the generic has no effect. It changes the following entities:

| Entity                                                   | Registers that are reset in addition                                |
| :------------------------------------------------------- | :------------------------------------------------------------------ |
| [osh_base_pl_stage](./osh_base_pl_stage.md)              | Data registers (_Out_Data_ is zero after reset)                     |
| [osh_axi_lite_slave](../axi/osh_axi_lite_slave.md)       | Address, write data, byte enables, read data, read response, timer  |
| [osh_ft_ecc_monitor](../ft/osh_ft_ecc_monitor.md)        | Read data registers (_Rd_SecCnt_, _Rd_DedCnt_)                      |
| [osh_ft_ram_sp_scrub](../ft/osh_ft_ram_sp_scrub.md)      | Write-back data, decoder flags and wait counter of the scrubber     |

Memories are never reset: the RAM arrays and the read data registers of the RAMs (including the additional stages of
_RdLatency_g_ > 1), also when they are implemented in flip-flops. Their content is written before it is read, and in the
_ft_ entities it is protected by the SECDED code.

## Recovery of State Machines

A state machine leaves a state code that no state uses (after an upset of the state register) only if synthesis
implements its _when others_ branch. Synthesis tools extract state machines, may re-encode them (for example one-hot)
and treat the codes that cannot be reached as "don't care", which removes the recovery. For a state register of type
_std_logic_vector_ with named state constants, the following attributes on the register signal keep the encoding and
the next-state logic as written, including the _when others_ branch:

| Tool     | Attribute               | Constant in [osh_base_pkg_attribute](./osh_base_pkg_attribute.md) |
| :------- | :---------------------- | :----------------------------------------------------------------- |
| Vivado   | _fsm_encoding_ = "none" | _FsmEncoding_SuppressExtraction_c_                                 |
| Synplify | _syn_preserve_ = 1      | _SynPreserve_SuppressChanges_c_                                    |

```vhdl
signal r, r_next : TwoProcess_r;

attribute fsm_encoding of r : signal is FsmEncoding_SuppressExtraction_c;
attribute syn_preserve of r : signal is SynPreserve_SuppressChanges_c;
```

The attributes act on all registers of the signal; Synplify then also keeps registers with a constant value. Synplify
still treats unreachable codes as "don't care" with _syn_state_machine_ = false or _syn_encoding_ = "original";
_syn_preserve_ stops these sequential optimizations as well. With local or distributed TMR, the copies carry
_syn_preserve_ and _dont_touch_, under which neither tool extracts a state machine.

This was checked with a nine-state machine (four state bits, seven unused codes) in Vivado 2022.1 (UltraScale+) and
Synplify Pro of Libero SoC 2025.2 (PolarFire), in both reset styles: without the attributes both tools encoded the state
machine one-hot, and from many of the unused one-hot codes the state machine never returned to a state; with the
attributes the state register kept its four bits and every unused code led to the recovery state of the _when others_
branch at the next clock edge.

For an enumerated state type the unused codes are not values of the type, so the language defines no recovery for
them. Such state machines, also those of _Open Logic_, rely on the safe state machine option of the synthesis tool.
