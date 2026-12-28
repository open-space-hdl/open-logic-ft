---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a sample and hold for fixed-point numbers. The output holds the last
-- sampled value until a new sample is taken.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/fix/olo_fix_sample_hold.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_sample_hold.
-- Wrappers:
--   osh_fix_sample_hold              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_sample_hold_dtmr         ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_sample_hold_core is
    generic (
        Fmt_g        : string;
        ResetValue_g : real       := 0.0;
        ResetValid_g : boolean    := true;
        Tmr_g        : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Data   : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(Fmt_g) - 1 downto 0);
        In_Valid  : in    tmr_sl_t(Tmr_g'range);
        -- Output
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(Fmt_g) - 1 downto 0);
        Out_Valid : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_sample_hold_core is

    -- String to en_cl_fix
    constant Fmt_c : FixFormat_t := cl_fix_format_from_string(Fmt_g);

    -- Reset value as std_logic_vector
    constant RstVal_c : std_logic_vector(cl_fix_width(Fmt_c) - 1 downto 0) := cl_fix_from_real(ResetValue_g, Fmt_c);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_fix_sample_hold_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- Instantiate base sample hold
    i_sample_hold : entity work.osh_base_sample_hold_core
        generic map (
            Width_g      => fixFmtWidthFromString(Fmt_g),
            ResetValue_g => RstVal_c,
            ResetValid_g => ResetValid_g,
            Tmr_g        => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Data   => In_Data,
            In_Valid  => In_Valid,
            Out_Data  => Out_Data,
            Out_Valid => Out_Valid
        );

end architecture;
