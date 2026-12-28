<img src="./Logo.png" alt="Logo" width="400">

[Back to **Entity List**](./EntityList.md)

# Selectable TMR

## Overview

Every module offers triple modular redundancy (TMR) in the source code, for synthesis tools without automatic TMR or
when the protection must not depend on a tool setting. There are three modes:

| Mode        | Registers | Logic and voters | Ports | Protects against                                                     |
| :---------- | :-------: | :--------------: | :---: | :------------------------------------------------------------------- |
| None        | 1         | 1                | 1     | -                                                                    |
| Local       | 3         | 1                | 1     | upsets of registers                                                  |
| Distributed | 3         | 3                | 3     | upsets of registers, transients in the logic, configuration upsets (see [Limits](#limits)) |

Without TMR (the default), nothing is triplicated. The function, the latency and the throughput are the same in all
modes. The only entities without TMR modes are the simulation entities _osh_fix_to_real_ and _osh_fix_sim_..._, and
_osh_fix_from_real_, which is a constant.

Arithmetic pipelines are triplicated in a different way, see [Pipelines](#pipelines-area-fix).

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
-- Local TMR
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
- The copies carry synthesis attributes that keep the tools from merging them: _dont_touch_ (Vivado), _syn_preserve_ and
  _syn_keep_ (Synplify, Efinity, Gowin), _preserve_ and _dont_merge_ (Quartus).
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

## Limits

- The clocks are not triplicated.
- Local TMR does not protect the logic (except for [pipelines](#pipelines-area-fix)), the voters and the memories. This
  includes RAMs with _RamStyle_g_ = "registers", for example the internal FIFOs of _osh_ft_axi_master_simple_ and the
  packet FIFO in _osh_ft_fifo_packet_. The data of the _ft_ RAMs is protected by the ECC in every mode.
- With distributed TMR and three RAMs, the read data is voted before the ECC decoder of the _ft_ modules. An upset in
  one RAM is therefore masked, but neither reported as a corrected error nor written back by the scrubber.
- Placement is up to the tool: one upset of the configuration memory can only affect one copy if the copies do not share
  routing resources. Configuration scrubbing is still required, because errors accumulate otherwise.
- Do not combine the modules with the automatic TMR of a synthesis tool.
- Check in the report after place and route that the number of registers has tripled. The modules have been synthesized
  with GHDL, but not yet with the tools of the FPGA vendors.

## Rules for the Source Code

1. Modules instantiate cores, never wrappers.
2. The wrappers are generated from the core entity. Change the core, then run `python3 tools/gen_wrappers.py`. With
   `--check`, the script fails if a generated file is out of date.
3. Every register is voted once per copy of the logic: `r_vote(copy) <= vote(r)`. The logic reads `r_vote` (variable _c_
   in the combinatorial process), never `r`.
4. Memories are not corrected. They are voted after the read.
5. Synchronizer chains have no logic between their registers. They are voted after the last stage.
6. Arithmetic pipelines are entities `osh_<area>_<name>_pipe` with plain ports and without any TMR. They must not
   contain state: every register gets a new value when data flows, and accumulators restart with every result. The
   script generates the core, which contains the copies of the pipeline and the voters. A pipeline instantiates other
   pipelines, never cores.
7. The copies of a pipeline are kept apart by attributes on the instance (_dont_touch_, _keep_hierarchy_ for Vivado).
   Attributes on the registers would prevent the packing into DSP blocks.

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
