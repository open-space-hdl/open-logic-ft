<img src="./Logo.png" alt="Logo" width="400">

[Back to **Entity List**](./EntityList.md)

# osh Modules: Selectable TMR

## Overview

The _osh_ modules (Open Space HDL) replace the _olo_ entities in designs that need triple modular redundancy (TMR) in
the source code. They have the function, the generics and the ports of the _olo_ entities, plus three TMR modes:

| Mode        | Registers | Logic and voters | Ports | Protects against                                                     |
| :---------- | :-------: | :--------------: | :---: | :------------------------------------------------------------------- |
| None        | 1         | 1                | 1     | -                                                                    |
| Local       | 3         | 1                | 1     | upsets of registers                                                  |
| Distributed | 3         | 3                | 3     | upsets of registers, transients in the logic, configuration upsets (see [Limits](#limits)) |

There is an _osh_ module for every _olo_ entity of all areas, with the same name after the prefix. The only exceptions
are the simulation entities _olo_fix_to_real_ and _olo_fix_sim_..._, and _olo_fix_from_real_, which is a constant. The
function of each module is described on the page of the _olo_ entity, see [Entity List](./EntityList.md).

Arithmetic pipelines are triplicated in a different way, see [Pipelines](#pipelines-area-fix).

## Entities

Every module consists of three entities:

| Entity                    | Ports                            | TMR mode                                                       |
| :------------------------ | :------------------------------- | :------------------------------------------------------------- |
| `osh_<area>_<name>`       | as `olo_<area>_<name>`           | `Tmr_g = "NONE"` (default) or `"LOCAL"`                        |
| `osh_<area>_<name>_dtmr`  | one set per copy: `_0`, `_1`, `_2` | always distributed                                           |
| `osh_<area>_<name>_core`  | arrays with one element per copy | `Tmr_g => TmrNone_c`, `TmrLocal_c` or `TmrDistributed_c`       |

Use the first two in a design, and the core inside other modules with selectable TMR. Clocks are shared by all copies in
all three entities.

```vhdl
-- Local TMR
i_fifo : entity work.osh_base_fifo_sync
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
i_fifo_dtmr : entity work.osh_base_fifo_sync_dtmr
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

## Differences to the olo Entities

- _Tmr_g_ is a string and selects the mode. The generic _SyncTmr_g_ does not exist: synchronizers follow _Tmr_g_.
- In modules with the generic _ResetAll_g_, local and distributed TMR reset every register, as with _ResetAll_g_ = true.
  In all other modules, only the registers that hold state are reset, as in the _olo_ entities. The copies of the
  remaining registers are equal after the first clock edge, because every copy loads a value computed from the voted
  one.
- The cores and the `_dtmr` entities of modules with a RAM have the generic _RamTmr_g_. With _false_, the three copies
  of the logic share one RAM. The RAM and its input voters are then single points of failure.
- Constants of _olo_intf_i2c_master_pkg_ are in _osh_intf_i2c_master_pkg_, and every `olo_<area>_pkg_<name>` has a copy
  with the prefix _osh_. The same applies to _olo_fix_pkg_ and _olo_fix_lin_approx_pkg_.
- _olo_fix_lin_approx_ (Python) generates entities that contain _olo_fix_lin_approx_calc_ and the table. For TMR, change
  the generated entity: use _osh_fix_lin_approx_calc_ and one table per copy.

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
- Check in the report after place and route that the number of registers has tripled.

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

The testbenches of the _olo_ entities also run on the _osh_ modules. The option _--osh_ of _sim/run.py_ replaces the
_olo_ entities by adapters around the _osh_ modules. With distributed TMR, the adapters also check that all copies of
every output are equal in every time step.

```shell
cd sim
python3 run.py --osh NONE
python3 run.py --osh LOCAL "olo_tb.olo_base_*"
python3 run.py --osh DISTRIBUTED
python3 run.py --osh SINGLE_RAM         # distributed TMR with RamTmr_g = false
```

The synthesis configurations are derived from the ones of the _olo_ entities (see
[inference_test](../tools/inference_test/inference_test.md)):

```shell
cd tools/inference_test
python3 osh_config.py
python3 InferenceTest.py --yml=./yaml/osh.yml --tool=vivado --entity=osh_base_fifo_sync_dtmr
```
