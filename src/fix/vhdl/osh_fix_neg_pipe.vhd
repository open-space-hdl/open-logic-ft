---------------------------------------------------------------------------------------------------
-- Copyright (c) 2025 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements the cl_fix_neg function as entity. Includes pipeline stages
-- and allows usage from Verilog.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/fix/olo_fix_neg.md
--
-- Pipeline without protection, derived from olo_fix_neg.
-- osh_fix_neg_core contains one pipeline per copy of the registers and votes the outputs.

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

---------------------------------------------------------------------------------------------------
-- Entity Declaration
---------------------------------------------------------------------------------------------------
entity osh_fix_neg_pipe is
    generic (
        -- Formats / Round / Saturate
        AFmt_g      : string;
        ResultFmt_g : string;
        Round_g     : string  := FixRound_Trunc_c;
        Saturate_g  : string  := FixSaturate_Warn_c;
        -- Registers
        OpRegs_g    : natural := 1;
        RoundReg_g  : string  := "YES";
        SatReg_g    : string  := "YES"
    );
    port (
        -- Control Ports
        Clk         : in    std_logic := '0';
        Rst         : in    std_logic := '0';
        -- Input
        In_Valid    : in    std_logic := '1';
        In_A        : in    std_logic_vector(fixFmtWidthFromString(AFmt_g) - 1 downto 0);
        -- Output
        Out_Valid   : out   std_logic;
        Out_Result  : out   std_logic_vector(fixFmtWidthFromString(ResultFmt_g) - 1 downto 0)
    );
end entity;

architecture rtl of osh_fix_neg_pipe is

    -- String to en_cl_fix
    constant AFmt_c : FixFormat_t := cl_fix_format_from_string(AFmt_g);

    -- Constants
    constant NegFmt_c : FixFormat_t := cl_fix_neg_fmt(AFmt_c);

    -- Signals
    signal Neg_Valid    : std_logic;
    signal Neg_DataComb : std_logic_vector(cl_fix_width(NegFmt_c) - 1 downto 0);
    signal Neg_Data     : std_logic_vector(cl_fix_width(NegFmt_c) - 1 downto 0);

begin

    -- Operation
    Neg_DataComb <= cl_fix_neg(In_A, AFmt_c, NegFmt_c, Trunc_s, Warn_s);

    -- Op Register
    i_reg : entity work.osh_fix_private_optional_reg
        generic map (
            Width_g    => cl_fix_width(NegFmt_c),
            Stages_g   => OpRegs_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Valid  => In_Valid,
            In_Data   => Neg_DataComb,
            Out_Valid => Neg_Valid,
            Out_Data  => Neg_Data
        );

    -- Resize
    i_round : entity work.osh_fix_resize_pipe
        generic map (
            AFmt_g      => to_string(NegFmt_c),
            ResultFmt_g => ResultFmt_g,
            Round_g     => Round_g,
            Saturate_g  => Saturate_g,
            RoundReg_g  => RoundReg_g,
            SatReg_g    => SatReg_g
        )
        port map (
            Clk         => Clk,
            Rst         => Rst,
            In_Valid    => Neg_Valid,
            In_A        => Neg_Data,
            Out_Valid   => Out_Valid,
            Out_Result  => Out_Result
        );

end architecture;
