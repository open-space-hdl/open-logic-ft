---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Implements full flow-control handling (including Ready/backpressure) for
-- processing entities that do not support flow-control natively.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_flowctrl_handler.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_flowctrl_handler.
-- Wrappers:
--   osh_base_flowctrl_handler        plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_flowctrl_handler_dtmr   ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_flowctrl_handler_core is
    generic (
        InWidth_g         : positive;
        OutWidth_g        : positive;
        SamplesToAbsorb_g : positive;
        RamStyle_g        : string     := "auto";
        RamBehavior_g     : string     := "RBW";
        Tmr_g             : tmr_mode_t := TmrNone_c;
        RamTmr_g          : boolean    := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Input Data
        In_Data        : in    tmr_slv_t(Tmr_g'range)(InWidth_g - 1 downto 0);
        In_Valid       : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready       : out   tmr_sl_t(Tmr_g'range);
        -- Output Data
        Out_Data       : out   tmr_slv_t(Tmr_g'range)(OutWidth_g - 1 downto 0);
        Out_Valid      : out   tmr_sl_t(Tmr_g'range);
        Out_Ready      : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        -- Data to Processing
        ToProc_Data    : out   tmr_slv_t(Tmr_g'range)(InWidth_g - 1 downto 0);
        ToProc_Valid   : out   tmr_sl_t(Tmr_g'range);
        -- Data from Processing
        FromProc_Data  : in    tmr_slv_t(Tmr_g'range)(OutWidth_g - 1 downto 0);
        FromProc_Valid : in    tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_flowctrl_handler_core is

    -- Constants
    constant EntityName_c : string   := "osh_base_flowctrl_handler";
    constant FifoDepth_c  : positive := 2*(SamplesToAbsorb_g+2);
    -- FIFO Signals
    signal Fifo_InReady   : tmr_sl_t(Tmr_g'range);
    signal Fifo_HalfEmpty : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_flowctrl_handler_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        -- *** Input Logic ***
        In_Ready(copy)     <= Fifo_HalfEmpty(copy);
        ToProc_Data(copy)  <= In_Data(copy);
        ToProc_Valid(copy) <= In_Valid(copy) and Fifo_HalfEmpty(copy); -- Only forward data when FIFO is guaranteed to accept result

        -- *** Assertions ***
        -- synthesis translate_off
        p_assert : process (Clk) is
        begin
            if rising_edge(Clk) then
                assert (Fifo_InReady(copy) = '1' or FromProc_Valid(copy) /= '1')
                    report errorMessage(EntityName_c, "FIFO is full upon FromProc_Valid = '1'")
                    severity error;
            end if;
        end process;

        -- synthesis translate_on

    end generate;

    -- *** FIFO Instantiation ***
    i_fifo : entity work.osh_base_fifo_sync_core
        generic map (
            Width_g         => OutWidth_g,
            Depth_g         => FifoDepth_c,
            AlmEmptyOn_g    => true,
            AlmEmptyLevel_g => FifoDepth_c/2,
            RamStyle_g      => RamStyle_g,
            RamBehavior_g   => RamBehavior_g,
            Tmr_g           => Tmr_g,
            RamTmr_g        => RamTmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Data   => FromProc_Data,
            In_Valid  => FromProc_Valid,
            In_Ready  => Fifo_InReady,
            Out_Data  => Out_Data,
            Out_Valid => Out_Valid,
            Out_Ready => Out_Ready,
            AlmEmpty  => Fifo_HalfEmpty
        );

end architecture;
