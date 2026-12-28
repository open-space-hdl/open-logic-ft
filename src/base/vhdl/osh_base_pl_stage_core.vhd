---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2023-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a pipelinestage with handshaking (AXI-S Ready/Valild). The
-- pipeline stage ensures all signals are registered in both directions (including
-- Ready). This is important to break long logic chains that can occur in the RDY
-- paths because Rdy is often forwarded asynchronously.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_pl_stage.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_pl_stage.
-- Wrappers:
--   osh_base_pl_stage                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_pl_stage_dtmr           ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_pl_stage_core is
    generic (
        Width_g      : positive;
        UseReady_g   : boolean    := true;
        Stages_g     : natural    := 1;
        AsyncReset_g : boolean    := false;
        ResetAll_g   : boolean    := false;
        Tmr_g        : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Data   : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        -- Output
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Ready : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_pl_stage_core is

    -- Signals between the stages, one element per stage
    type DataStages_t is array (natural range <>) of tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    type CtrlStages_t is array (natural range <>) of tmr_sl_t(Tmr_g'range);

    signal Data  : DataStages_t(0 to Stages_g);
    signal Valid : CtrlStages_t(0 to Stages_g);
    signal Ready : CtrlStages_t(0 to Stages_g);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_pl_stage_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- *** One or more stages ***
    g_nonzero : if Stages_g > 0 generate

        Valid(0) <= In_Valid;
        In_Ready <= Ready(0);
        Data(0)  <= In_Data;

        g_stages : for i in 0 to Stages_g - 1 generate

            i_stg : entity work.osh_base_private_pl_stage_single_core
                generic map (
                    Width_g      => Width_g,
                    UseReady_g   => UseReady_g,
                    AsyncReset_g => AsyncReset_g,
                    ResetAll_g   => ResetAll_g,
                    Tmr_g        => Tmr_g
                )
                port map (
                    Clk       => Clk,
                    Rst       => Rst,
                    In_Valid  => Valid(i),
                    In_Ready  => Ready(i),
                    In_Data   => Data(i),
                    Out_Valid => Valid(i + 1),
                    Out_Ready => Ready(i + 1),
                    Out_Data  => Data(i + 1)
                );

        end generate;

        Out_Valid       <= Valid(Stages_g);
        Ready(Stages_g) <= Out_Ready;
        Out_Data        <= Data(Stages_g);

    end generate;

    -- *** Zero stages ***
    g_zero : if Stages_g = 0 generate
        Out_Valid <= In_Valid;
        Out_Data  <= In_Data;
        In_Ready  <= Out_Ready;
    end generate;

end architecture;
