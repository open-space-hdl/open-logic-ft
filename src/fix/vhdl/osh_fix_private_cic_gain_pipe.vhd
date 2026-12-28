---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Gain correction of the CIC decimators: format conversion and multiplication.
--
-- Pipeline without protection, derived from olo_fix_cic_dec_tdm of Open Logic.
-- osh_fix_private_cic_gain_core contains one pipeline per copy of the registers and votes the outputs.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_array.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_private_cic_gain_pipe is
    generic (
        InFmt_g     : string;
        GcInFmt_g   : string;
        CoefFmt_g   : string;
        OutFmt_g    : string;
        Round_g     : string;
        Saturate_g  : string;
        FixedCoef_g : boolean
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    std_logic;
        -- Input
        In_Valid  : in    std_logic;
        In_Data   : in    std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Coef   : in    std_logic_vector(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);
        -- Output
        Out_Valid : out   std_logic;
        Out_Data  : out   std_logic_vector(fixFmtWidthFromString(OutFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_cic_gain_pipe is

    signal GcIn_0   : std_logic_vector(fixFmtWidthFromString(GcInFmt_g) - 1 downto 0);
    signal GcVld_0  : std_logic;
    signal GcCoef_0 : std_logic_vector(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);

begin

    -- Coefficient (the register of a runtime coefficient can be packed into the DSP block)
    g_fixed_coef : if FixedCoef_g generate
        GcCoef_0 <= In_Coef;
    end generate;

    g_runtime_coef : if not FixedCoef_g generate

        p_coef : process (Clk) is
        begin
            if rising_edge(Clk) then
                GcCoef_0 <= In_Coef;
            end if;
        end process;

    end generate;

    -- Resize
    i_gc_resize : entity work.osh_fix_resize_pipe
        generic map (
            AFmt_g      => InFmt_g,
            ResultFmt_g => GcInFmt_g,
            Round_g     => FixRound_Trunc_c,
            Saturate_g  => Saturate_g,
            RoundReg_g  => "auto",
            SatReg_g    => "auto"
        )
        port map (
            Clk        => Clk,
            Rst        => Rst,
            In_Valid   => In_Valid,
            In_A       => In_Data,
            Out_Valid  => GcVld_0,
            Out_Result => GcIn_0
        );

    -- Multiplier

    i_gc_mult : entity work.osh_fix_mult_pipe
        generic map (
            AFmt_g      => GcInFmt_g,
            BFmt_g      => CoefFmt_g,
            ResultFmt_g => OutFmt_g,
            Round_g     => Round_g,
            Saturate_g  => Saturate_g,
            OpRegs_g    => 1,
            RoundReg_g  => "auto",
            SatReg_g    => "auto"
        )
        port map (
            Clk        => Clk,
            Rst        => Rst,
            In_Valid   => GcVld_0,
            In_A       => GcIn_0,
            In_B       => GcCoef_0,
            Out_Valid  => Out_Valid,
            Out_Result => Out_Data
        );

end architecture;
