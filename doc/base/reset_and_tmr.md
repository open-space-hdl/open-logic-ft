<img src="../Logo.png" alt="Logo" width="400">

# Reset Style and Local TMR

[Back to **Entity List**](../EntityList.md)

## Overview

IP cores for space applications often need two properties that are a matter of the synthesis flow in most other
designs:

- **A selectable reset style.** ASIC flows and flash- or antifuse-based FPGAs usually require asynchronous resets,
  SRAM-based FPGA flows prefer synchronous resets. A core uses one style for all of its registers, which avoids mixed
  reset trees.
- **Triple modular redundancy (TMR) of the registers as an option in the source code**, for synthesis tools without
  automatic TMR or when the protection must not depend on a tool setting.

The entities listed below support both through three generics. All three default to _false_, which is the behavior of
_Open Logic_ described in [Conventions](../Conventions.md): synchronous reset of the registers that hold state, no
triplication. With the defaults the implementation is unchanged.

| Generic      | Type    | Default | Effect                                                                                       |
| :----------- | :------ | :------ | :------------------------------------------------------------------------------------------- |
| AsyncReset_g | boolean | false   | **false**: synchronous reset<br>**true**: asynchronous reset of every register               |
| ResetAll_g   | boolean | false   | **false**: only registers that hold state are reset<br>**true**: every register is reset     |
| Tmr_g        | boolean | false   | **true**: every register three times with a bitwise majority voter (local TMR)               |

Entities that instantiate other entities of this list pass the generics on.

The [osh modules](../osh_modules.md) offer local and distributed TMR for all entities of the areas _base_, _axi_, _intf_
and _ft_.

| Area | Entities                                                                                                     |
| :--- | :----------------------------------------------------------------------------------------------------------- |
| base | [olo_base_fifo_sync](./olo_base_fifo_sync.md), [olo_base_ram_sp](./olo_base_ram_sp.md), [olo_base_ram_sdp](./olo_base_ram_sdp.md), [olo_base_pl_stage](./olo_base_pl_stage.md), [olo_base_arb_prio](./olo_base_arb_prio.md), [olo_base_strobe_gen](./olo_base_strobe_gen.md), [olo_base_strobe_div](./olo_base_strobe_div.md), [olo_base_crc](./olo_base_crc.md) |
| axi  | [olo_axi_lite_slave](../axi/olo_axi_lite_slave.md)                                                           |
| intf | [olo_intf_sync](../intf/olo_intf_sync.md)                                                                    |
| ft   | [olo_ft_fifo_sync](../ft/olo_ft_fifo_sync.md), [olo_ft_ram_sp](../ft/olo_ft_ram_sp.md), [olo_ft_ram_sp_scrub](../ft/olo_ft_ram_sp_scrub.md), [olo_ft_ecc_encode](../ft/olo_ft_ecc_encode.md), [olo_ft_ecc_decode](../ft/olo_ft_ecc_decode.md), [olo_ft_ecc_monitor](../ft/olo_ft_ecc_monitor.md) |

[olo_base_reset_gen](./olo_base_reset_gen.md) has no such generics: its generic _AsyncResetOutput_g_ selects the reset
style of its output and _SyncTmr_g_ triplicates its synchronizer chains. With _RstPulseCycles_g_ <= 3 it has no other
registers; the counter that prolongs the reset pulse for larger values is not triplicated.

## Reset Style (AsyncReset_g)

With _AsyncReset_g_ = false (default), all registers are reset synchronously to the clock, as everywhere in _Open
Logic_. The reset input may then be driven by logic, for example to flush a FIFO.

With _AsyncReset_g_ = true, the reset acts on the registers without a clock edge, and every register is reset (as with
_ResetAll_g_ = true), so that no register uses the reset as a clock enable. This applies to every reset input of the
entity (also _Rd_Rst_ of [olo_base_ram_sdp](./olo_base_ram_sdp.md)). The reset input must then fulfill the usual
conditions of an asynchronous reset:

- It is free of glitches: drive it from a register or from a reset generator, never from combinational logic. To
  flush a FIFO, generate the flush reset in a register.
- It is released synchronously to the clock of the entity, so that the recovery and removal times of the registers
  are met. [olo_base_reset_gen](./olo_base_reset_gen.md) with _AsyncResetOutput_g_ = true asserts its output
  asynchronously and releases it synchronously.

The clock-to-output behavior is the same in both styles, only the reset is asynchronous.

## Reset of all Registers (ResetAll_g)

By default, _Open Logic_ resets only the registers that hold state (state machines, counters, valid flags). Data and
pipeline registers keep their value during reset, which keeps the fanout of the reset low.

With _ResetAll_g_ = true, every register is reset; data registers are reset to zero. In entities that already reset all
of their registers the generic has no effect. It changes the following entities:

| Entity                                                   | Registers that are reset in addition                                |
| :------------------------------------------------------- | :------------------------------------------------------------------ |
| [olo_base_pl_stage](./olo_base_pl_stage.md)              | Data registers (_Out_Data_ is zero after reset)                     |
| [olo_axi_lite_slave](../axi/olo_axi_lite_slave.md)       | Address, write data, byte enables, read data, read response, timer  |
| [olo_ft_ecc_monitor](../ft/olo_ft_ecc_monitor.md)        | Read data registers (_Rd_SecCnt_, _Rd_DedCnt_)                      |
| [olo_ft_ram_sp_scrub](../ft/olo_ft_ram_sp_scrub.md)      | Write-back data, decoder flags and wait counter of the scrubber     |

Memories are never reset: the RAM arrays and the read data registers of the RAMs (including the additional stages of
_RdLatency_g_ > 1), also when they are implemented in flip-flops. Their content is written before it is read, and in the
_ft_ entities it is protected by the SECDED code.

## Local TMR (Tmr_g)

With _Tmr_g_ = true, every register of the entity is implemented three times. A bitwise majority voter (see
[olo_base_pkg_tmr](./olo_base_pkg_tmr.md)) selects the value that at least two copies hold, and every copy loads the
next value computed from the voted value. An upset of a register in one copy is therefore outvoted at once and
overwritten at the next clock edge; upsets do not accumulate over time. The latency does not change.

The combinational logic and the clock and reset nets are not triplicated (local TMR). Single-event transients in the
logic and upsets of the configuration memory of SRAM-based FPGAs are covered by the technology and the tool flow
(configuration scrubbing, distributed TMR of the synthesis tool), not by this option.

Further properties:

- All registers of the copies are reset (as with _ResetAll_g_ = true), so the three copies start with the same value.
- The voters add one logic level after every register. The cost is about three times the registers plus one look-up
  table per register bit for the voters.
- In simulation, the voters add delta cycles: a register output changes a few delta cycles later after the clock edge
  than without _Tmr_g_. Synchronous logic is not affected. A testbench that checks an output in the same time step as
  the clock edge, without waiting for the next edge or a time step, can see the value before the edge; check outputs
  after the clock edge instead (for example at the falling edge).
- The copies carry synthesis attributes from [olo_base_pkg_attribute](./olo_base_pkg_attribute.md) that keep the tools
  from merging them: _syn_preserve_ (Synplify, Efinity, Gowin), _dont_touch_ (Vivado), _preserve_ and _dont_merge_
  (Quartus). _syn_radhardlevel_ = "none" keeps the automatic TMR of Synplify from triplicating the copies once more.
  Synplify still removes the copies of registers whose outputs are not used, like other unused logic.
- Check in the synthesis report that the number of registers has tripled. The entities of this page were synthesized
  with all outputs used in five configurations (default, _AsyncReset_g_, _ResetAll_g_, _Tmr_g_, _Tmr_g_ with
  _AsyncReset_g_):
  - Synplify Pro of Libero SoC 2025.2 (PolarFire): all copies are kept by _syn_preserve_; _dont_touch_ or _keep_
    alone do not keep them.
  - Vivado 2022.1 (UltraScale+): all copies are kept by _dont_touch_, also after _opt_design_; _keep_ keeps them as
    well, _syn_preserve_ alone does not. With _dont_touch_ on the copies, Vivado may implement the synchronous reset
    in the logic before the D input instead of the reset pin of the flip-flop; the reset stays synchronous.
  - GHDL synthesis: the copies are kept without attributes.
  - Yosys 0.69 reading the Verilog netlist of the GHDL synthesis merges the copies: the attributes arrive as
    attributes of nets, not of the registers. The flow with the GHDL plugin of Yosys has not been checked.

  In both tools every register that is reset used the reset of the selected style: the asynchronous reset input of
  the flip-flop with _AsyncReset_g_ = true, a synchronous reset otherwise.

Not triplicated, by design:

- Memories (RAM arrays and RAM read data registers): they are protected by the SECDED code of the _ft_ entities.
- The error injection latches of [olo_ft_ecc_encode](../ft/olo_ft_ecc_encode.md) and
  [olo_ft_ecc_decode](../ft/olo_ft_ecc_decode.md): an upset in a latch flips one bit of one codeword, which the SECDED
  code corrects.
- The synchronizer chains of [olo_intf_sync](../intf/olo_intf_sync.md) are triplicated as with _SyncTmr_g_ = true:
  three chains with one voter after the last stage, no voters between the stages (see
  [Clock Crossing Principles](./clock_crossing_principles.md#radiation-hardening)).

_Tmr_g_ and the automatic TMR of the synthesis tool are alternatives: use one of them for an entity. Without _Tmr_g_,
all registers are left to the automatic TMR of the tool, as described in
[Protection Scope](../ft/olo_ft_principles.md#protection-scope).

### Fault Injection in Simulation

Every copy has its own reset net _CopyRst_ in the generate block _g_copy(i)_ of the triplicated register block. A
testbench upsets one copy by forcing this net through a VHDL-2008 external name; the copy is then reset while the other
two keep their value. The names of the register blocks are _g_reg_tmr_ (registers of the two-process record),
_g_rdvalid_tmr_ or _g_valid_tmr_ (read valid pipeline of the RAMs) and _g_tmr_ (output registers of
[olo_base_arb_prio](./olo_base_arb_prio.md)). Example:

```vhdl
alias CopyRst is << signal .my_tb.i_fifo.g_reg_tmr.g_copy(1).CopyRst : std_logic >>;
...
CopyRst <= force '1';
wait until rising_edge(Clk);
CopyRst <= release;
```

With the asynchronous reset, the copy keeps its reset value after the release until the next clock edge; keep
upsets of different copies at least three clock cycles apart, otherwise two copies can hold a wrong value at the same
time. The upset testbenches of _Open Logic_ (_\*\_seu_tb.vhd_) use this mechanism. GHDL with the LLVM backend does not
support external names; these testbenches are skipped there.

## Recovery of State Machines

A state machine leaves a state code that no state uses (after an upset of the state register) only if synthesis
implements its _when others_ branch. Synthesis tools extract state machines, may re-encode them (for example one-hot)
and treat the codes that cannot be reached as "don't care", which removes the recovery. For a state register of type
_std_logic_vector_ with named state constants, the following attributes on the register signal keep the encoding and
the next-state logic as written, including the _when others_ branch:

| Tool     | Attribute               | Constant in [olo_base_pkg_attribute](./olo_base_pkg_attribute.md) |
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
_syn_preserve_ stops these sequential optimizations as well. With _Tmr_g_ = true, the copies carry _syn_preserve_ and
_dont_touch_, under which neither tool extracts a state machine.

This was checked with a nine-state machine (four state bits, seven unused codes) in Vivado 2022.1 (UltraScale+) and
Synplify Pro of Libero SoC 2025.2 (PolarFire), in both reset styles: without the attributes both tools encoded the state
machine one-hot, and from many of the unused one-hot codes the state machine never returned to a state; with the
attributes the state register kept its four bits and every unused code led to the recovery state of the _when others_
branch at the next clock edge.

For an enumerated state type the unused codes are not values of the type, so the language defines no recovery for
them. Such state machines, also those of _Open Logic_, rely on the safe state machine option of the synthesis tool.
