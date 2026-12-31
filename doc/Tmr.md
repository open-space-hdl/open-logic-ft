<img src="./Logo.png" alt="Logo" width="400">

[Back to **Entity List**](./EntityList.md)

# Selectable TMR

## Overview

Every module offers triple modular redundancy (TMR) in the source code, for synthesis tools without automatic TMR or
when the protection must not depend on a tool setting. There are three modes:

| Mode        | Registers | Logic and voters | Ports | Protects against                                                     |
| :---------- | :-------: | :--------------: | :---: | :------------------------------------------------------------------- |
| None        | 1         | 1                | 1     | -                                                                    |
| Local       | 3         | 1                | 1     | upsets of registers, **not suitable for SRAM-based FPGAs**           |
| Distributed | 3         | 3                | 3     | upsets of registers, transients in the logic, configuration upsets (see [Limits](#limits)) |

See [Choosing the Mode](#choosing-the-mode) before using TMR.

Without TMR (the default), nothing is triplicated. The function, the latency and the throughput are the same in all
modes. The only entities without TMR modes are the simulation entities _osh_fix_to_real_ and _osh_fix_sim_..._, and
_osh_fix_from_real_, which is a constant.

Arithmetic pipelines are triplicated in a different way, see [Pipelines](#pipelines-area-fix).

## Choosing the Mode

The technology of the configuration memory decides which mode is useful:

- **SRAM-based FPGAs** (for example AMD 7 series, UltraScale+ and Versal): use distributed TMR, together with
  configuration scrubbing and [one placement region per copy](#placement-and-check-in-vivado). **Do not use local TMR.**
  An upset of the configuration memory changes the logic or the routing, which exist only once with local TMR. The
  additional registers and voters need additional configuration bits, so the design fails more often than without TMR:
  fault injection into the routed netlists of ten modules (Zynq-7000) gave 1.9 times as many critical configuration
  bits. Only very small modules such as synchronizers have fewer.
- **Flash and antifuse FPGAs, ASICs**: the configuration does not change, so only registers, memories and transients
  matter. Local TMR protects the registers. Many tools for these devices insert TMR automatically, which needs no TMR in
  the source code.

## Entities

Every module consists of three entities:

| Entity                    | Ports                            | TMR mode                                                       |
| :------------------------ | :------------------------------- | :------------------------------------------------------------- |
| `osh_<area>_<name>`       | one set                          | `Tmr_g = "NONE"` (default) or `"LOCAL"`                        |
| `osh_<area>_<name>_dtmr`  | one set per copy: `_0`, `_1`, `_2` | always distributed                                           |
| `osh_<area>_<name>_core`  | arrays with one element per copy | `Tmr_g => TmrNone_c`, `TmrLocal_c` or `TmrDistributed_c`       |

Use the first two in a design, and the core inside other modules with selectable TMR. Clocks are shared by all copies in
all three entities. The pages of the modules describe the first entity; the other two have the same generics and, per
copy, the same ports.

```vhdl
-- Local TMR (not for SRAM-based FPGAs)
i_fifo : entity osh.osh_base_fifo_sync
    generic map (
        Width_g => 16,
        Depth_g => 32,
        Tmr_g   => "LOCAL"
    )
    port map (
        Clk      => Clk,
        Rst      => Rst,
        In_Data  => Data,
        -- ...
    );

-- Distributed TMR
i_fifo_dtmr : entity osh.osh_base_fifo_sync_dtmr
    generic map (
        Width_g => 16,
        Depth_g => 32
    )
    port map (
        Clk       => Clk,
        Rst_0     => Rst_0,
        Rst_1     => Rst_1,
        Rst_2     => Rst_2,
        In_Data_0 => Data_0,
        In_Data_1 => Data_1,
        In_Data_2 => Data_2,
        -- ...
    );
```

The inputs of the `_dtmr` entities have no default values on purpose: a copy that is not connected is a compile error.

## Generics

| Generic  | Entity               | Description                                                                        |
| :------- | :------------------- | :--------------------------------------------------------------------------------- |
| Tmr_g    | `osh_<area>_<name>`  | String: `"NONE"` or `"LOCAL"`. Any other value is an error.                         |
| RamTmr_g | `_dtmr` and `_core` of modules with a memory | Boolean, only used for distributed TMR.<br>**true** (default): one RAM per copy of the logic<br>**false**: the copies of the logic share one RAM. The RAM and its input voters are then single points of failure. |

TMR changes the reset of some registers:

- In modules with the generic _ResetAll_g_ (see [Reset Style](./base/reset_style.md)), local and distributed TMR reset
  every register, as with _ResetAll_g_ = true.
- In all other modules, only the registers that hold state are reset, in every mode. The copies of the remaining
  registers are equal after the first clock edge, because every copy loads a value computed from the voted one.

## Implementation

- Every register is implemented three times. A bitwise majority voter (see
  [osh_base_pkg_tmr](./base/osh_base_pkg_tmr.md)) selects the value that at least two copies hold, and every copy loads
  the next value computed from the voted one. An upset of one copy is outvoted at once and overwritten at the next clock
  edge, so upsets do not accumulate.
- The voters add one logic level after every register. Local TMR costs about three times the registers plus one look-up
  table per register bit, distributed TMR about three times the whole module plus the voters.
- Synchronizers are voted after the last stage only, see
  [clock crossing principles](./base/clock_crossing_principles.md#triplicated-synchronizers).
- The copies of the registers and the outputs of the voters carry synthesis attributes that keep the tools from merging
  them: _dont_touch_ (Vivado), _syn_preserve_ and _syn_keep_ (Synplify, Efinity, Gowin), _preserve_ and _dont_merge_
  (Quartus).
- Attributes are not enough for the voters: three voters with the same inputs are the same logic, and Vivado implements
  them once in spite of _dont_touch_. The voter of each copy therefore has an additional input _Bypass_, which selects
  the first register instead of the majority. The entity _osh_base_private_tmr_bypass_ drives it with a constant '0'
  that the tool cannot see, because the hierarchy of this entity is kept. For the tool, the voters of the copies are
  different logic. This usually needs no additional look-up tables, because a voter of three bits leaves inputs free.
- An upset that sets _Bypass_ of one copy is harmless: the registers are still equal, and the other copies vote.
- In simulation, the voters add delta cycles: a register output changes a few delta cycles later after the clock edge.
  Synchronous logic is not affected. Check outputs in a testbench after the clock edge, for example at the falling edge.

## Pipelines (Area fix)

Voters between the registers of a pipeline would prevent the synthesis tool from packing these registers into DSP
blocks. The arithmetic in the area _fix_ is therefore not voted register by register. There are three complete copies of
the pipeline, and only its outputs are voted. This is the same for local and distributed TMR:

- Both modes need three times the DSP blocks, and three times the tables of _osh_fix_sin_, _osh_fix_inv_, _osh_fix_log2_
  and _osh_fix_sqrt_.
- An upset is masked at the output. It is not corrected inside the pipeline, but it leaves the pipeline with the data.
- Transients in the logic of the pipeline are masked with local TMR, too.

Everything that holds state is voted register by register, as in the other areas: counters, integrators, phase
accumulators, serial CORDIC and divider, delay lines and the control of the FIR filters. Data and coefficient memories
are voted after the read.

There are two exceptions: the coefficients below stay in the DSP blocks until they are written again. An upset of one
copy is masked but remains, and the filter fails if a second copy of the same coefficient is hit later. Write these
coefficients periodically:

- _osh_fix_fir_dec_par_chtdm_ with _CoefWritable_g_ = true
- _osh_fix_madd_ with a coefficient on _InB_Data_ that is only loaded once

### Generated Entities

[olo_fix_lin_approx](./fix/olo_fix_lin_approx.md) (Python) generates entities that contain _osh_fix_lin_approx_calc_ and
one table. They have no TMR modes. For TMR, change the generated entity: use _osh_fix_lin_approx_calc_core_ and one
table per copy.

## Placement and Check in Vivado

Separate voters are not enough: the tool places logic of different copies in the same slice and routes it through the
same switches. One upset of the configuration memory can then affect two copies. The script _tools/vivado/tmr.tcl_
separates the copies and checks the result. It handles all instances of `osh_*_dtmr` entities in the design:

| Command                                | When                              | Function                                 |
| :------------------------------------- | :-------------------------------- | :--------------------------------------- |
| `osh_tmr::place <regions> ?instances?` | after _opt_design_, before _place_design_ | Places every copy in its own region. The regions must not overlap, and no other cells are placed in them. |
| `osh_tmr::check ?instances?`           | after _route_design_              | Stops with an error if logic is shared by several copies, or if the copies have a different number of registers or memories. Prints the number of slices that contain several copies. |

The optional list _instances_ selects other instances than the `osh_*_dtmr` entities, for example cores with
_TmrDistributed_c_.

Without a project:

```tcl
source <open-logic-root>/tools/vivado/tmr.tcl
opt_design
osh_tmr::place {CLOCKREGION_X0Y0 CLOCKREGION_X1Y0 CLOCKREGION_X1Y1}
place_design
route_design
osh_tmr::check
```

In a project, write the commands into two Tcl files (each with the _source_ command) and select these files in the
implementation settings as _tcl.post_ of _Opt Design_ (_place_) and _Route Design_ (_check_):

```tcl
set_property STEPS.OPT_DESIGN.TCL.POST <path>/tmr_place.tcl [get_runs impl_1]
set_property STEPS.ROUTE_DESIGN.TCL.POST <path>/tmr_check.tcl [get_runs impl_1]
```

_osh_tmr::place_ also sets _dont_touch_ on the memories and DSP blocks of the copies. Otherwise the placer can move the
output registers of all three block RAM copies into the region of one copy. The registers stay in the block RAM, even
if moving them would improve the timing.

The check does not cover logic outside of the instances. Triplicate this logic as well, otherwise it is a single point
of failure.

Result for ten modules on a Zynq-7000 (xc7z010, Vivado 2026.2, clock period 5 ns). Every single-bit fault was
injected into the routed netlist, for large modules a random sample. The faults cover the look-up tables and the routing
switches:

| Critical configuration bits                          | None   | Local  | Distributed | Distributed with regions |
| :--------------------------------------------------- | -----: | -----: | ----------: | -----------------------: |
| Bits that change the outputs                         | 46,411 | 86,276 | 0           | 0                        |
| Upper limit, if connected nets disturb each other    | 49,572 | 97,494 | 4,541       | 3,698                    |

- Without regions, 17 % to 91 % of the slices contain several copies. A fault of a complete look-up table site then
  changes the outputs in 543 of 1,235 cases, with regions in 0 of 416.
- Distributed TMR reduced the slack by up to 1.4 ns, and by up to 1.6 ns with regions.
- Not covered: tests in hardware, the clock network, the configuration of block RAMs, DSP blocks and slice control
  signals, and upsets of several bits.

**Attention:** _phys_opt_design_ of Vivado 2026.2 can change the function of an output port when a module is implemented
out of context. This happened once, for one copy of _M_Axi_RReady_ of _osh_axi_master_simple_dtmr_, and _check_ does not
detect it. It did not happen with an output delay constraint (_set_output_delay_) on the port or without the _rewire_
optimization. The results above are without this optimization for this module.

## Limits

- The clocks are not triplicated.
- Local TMR does not protect the logic (except for [pipelines](#pipelines-area-fix)), the voters and the memories. This
  includes RAMs with _RamStyle_g_ = "registers", for example the internal FIFOs of _osh_ft_axi_master_simple_ and the
  packet FIFO in _osh_ft_fifo_packet_. The data of the _ft_ RAMs is protected by the ECC in every mode.
- With distributed TMR and three RAMs, the read data is voted before the ECC decoder of the _ft_ modules. An upset in
  one RAM is therefore masked, but neither reported as a corrected error nor written back by the scrubber.
- Without [placement regions](#placement-and-check-in-vivado), the copies share routing resources, so a single upset of
  the configuration memory can affect two copies. Configuration scrubbing is required in any case, because errors
  accumulate otherwise.
- Do not combine the modules with the automatic TMR of a synthesis tool.
- Checked with Vivado 2026.2 on Zynq-7000 only. With other tools, check in the netlist after place and route that every
  copy has its own voters. GHDL with Yosys (Cologne Chip) merges the copies, because GHDL drops _keep_hierarchy_:
  distributed TMR is not effective with these tools.

## Rules for the Source Code

1. Modules instantiate cores, never wrappers.
2. The wrappers are generated from the core entity. Change the core, then run `python3 tools/gen_wrappers.py`. With
   `--check`, the script fails if a generated file is out of date.
3. Every register is voted once per copy of the logic: `r_vote(copy) <= vote(r, Bypass(copy))`. The logic reads `r_vote`
   (variable _c_ in the combinatorial process), never `r`. For the voters to stay apart:
   - Every voter gets the _Bypass_ of its own copy from one instance of _osh_base_private_tmr_bypass_ per core.
     The exception are voters that exist only once, in front of a single RAM (_RamTmr_g_ = false).
   - Every voted value is a signal with _dont_touch_ and _syn_keep_ (`r_vote` or `<Name>_Vote`). Do not vote inside an
     expression: the tool would combine the voter with the logic behind it.
   - These attributes are only active with TMR (_KeepInt_c_). If the tool implements the voted registers as shift
     registers, declare the signal in a generate statement for TMR only, as in _osh_base_delay_core_: in Vivado, even
     _dont_touch_ = false prevents the mapping to _SRL_ primitives.
   - Vote bit by bit with _tmrVote_, never by comparing whole values.
4. Memories are not corrected. They are voted after the read.
5. Synchronizer chains have no logic between their registers. They are voted after the last stage.
6. Arithmetic pipelines are entities `osh_<area>_<name>_pipe` with plain ports and without any TMR. They must not
   contain state: every register gets a new value when data flows, and accumulators restart with every result. The
   script generates the core, which contains the copies of the pipeline and the voters. A pipeline instantiates other
   pipelines, never cores.
7. The copies of a pipeline are kept apart by attributes on the instance (_dont_touch_, _keep_hierarchy_ for Vivado).
   Attributes on the registers would prevent the packing into DSP blocks.
8. Generate statements over the copies have the label `g_copy`, `g_reg...`, `g_pipe`, `g_chain`, `g_ram` or `g_mem`.
   _tools/vivado/tmr.tcl_ finds the copy of a register or memory with these labels.

## Simulation and Synthesis

All testbenches run in every TMR mode. The option _--tmr_ of _sim/run.py_ selects the mode of the modules under test:
adapters around the cores replace the wrappers. With distributed TMR, the adapters also check that all copies of every
output are equal in every time step.

```shell
cd sim
python3 run.py                          # without TMR
python3 run.py --tmr LOCAL "osh_tb.osh_base_*"
python3 run.py --tmr DISTRIBUTED
python3 run.py --tmr SINGLE_RAM         # distributed TMR with RamTmr_g = false
```

The testbenches `*_seu_tb.vhd` inject upsets into one copy at a time and check that the voted outputs do not change.
They instantiate the core with distributed TMR and reset one copy only: every copy has its own reset input. The
testbenches of the synchronizers force single registers instead.

```vhdl
i_dut : entity osh.osh_base_strobe_div_core
    generic map (
        Tmr_g => TmrDistributed_c
    )
    port map (
        Clk => Clk,
        Rst => RstTmr,  -- 0 to 2
        -- ...
    );

g_rst : for c in RstTmr'range generate
    RstTmr(c) <= Rst or UpsetRst(c);
end generate;
```

The synthesis configurations with TMR are derived from the ones without TMR (see
[inference_test](../tools/inference_test/inference_test.md)):

```shell
cd tools/inference_test
python3 tmr_config.py
python3 InferenceTest.py --yml=./yaml/tmr.yml --tool=vivado --entity=osh_base_fifo_sync_dtmr
```

## Differences to Open Logic

The modules are derived from the entities of [Open Logic](https://github.com/open-logic/open-logic). To move a design
from Open Logic, or from the tags up to `4.8.0-ft.4` of this repository:

- Replace the VHDL library _olo_ by _osh_. Both libraries can be used in the same design.
- Replace the prefix _olo_ by _osh_ in the names of entities and VHDL packages. The generics and ports of
  `osh_<area>_<name>` are the ones of `olo_<area>_<name>`, except for the TMR generics.
- _Tmr_g_ was a boolean of some entities in this repository: _true_ becomes `"LOCAL"`.
- _SyncTmr_g_ does not exist. Synchronizers follow _Tmr_g_.

These names keep _olo_ on purpose: the Python packages (_olo_fix_, _olo_base_rs_), the FuseSoC cores
and the verification components in _test/tb_.
