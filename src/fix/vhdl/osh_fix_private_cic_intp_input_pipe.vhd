---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Input register and gain correction of the CIC interpolator.
-- Operation_g: "MULT" (multiplication), "RESIZE" (correction by 1.0) or "NONE" (no correction, InFmt_g = OutFmt_g)
--
-- Pipeline without protection, derived from olo_fix_cic_intp_tdm_par of Open Logic.
-- osh_fix_private_cic_intp_input_core contains one pipeline per copy of the registers and votes the outputs.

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
entity osh_fix_private_cic_intp_input_pipe is
    generic (
        InFmt_g     : string;
        CoefFmt_g   : string;
        OutFmt_g    : string;
        Round_g     : string;
        Saturate_g  : string;
        Operation_g : string;
        FixedCoef_g : boolean
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    std_logic;
        -- Input
        In_Valid  : in    std_logic;
        In_Data   : in    std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Coef   : in    std_logic_vector(fixFmtWidthFromStringTolerant(CoefFmt_g) - 1 downto 0);
        -- Output
        Out_Valid : out   std_logic;
        Out_Data  : out   std_logic_vector(fixFmtWidthFromString(OutFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_cic_intp_input_pipe is

    signal Data_0  : std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
    signal Valid_0 : std_logic;

begin

    p_input : process (Clk) is
    begin
        if rising_edge(Clk) then
            Valid_0 <= In_Valid;
            if In_Valid = '1' then
                Data_0 <= In_Data;
            end if;
            if Rst = '1' then
                Valid_0 <= '0';
            end if;
        end if;
    end process;

    g_mult : if compareNoCase(Operation_g, "MULT") generate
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

        i_gc_mult : entity work.osh_fix_mult_pipe
            generic map (
                AFmt_g      => InFmt_g,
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
                In_Valid   => Valid_0,
                In_A       => Data_0,
                In_B       => GcCoef_0,
                Out_Valid  => Out_Valid,
                Out_Result => Out_Data
            );

    end generate;

    -- Multiplication by exactly 1.0 is equivalent to a resize to the gain correction output format (bit-true)
    g_resize : if compareNoCase(Operation_g, "RESIZE") generate

        i_gc_resize : entity work.osh_fix_resize_pipe
            generic map (
                AFmt_g      => InFmt_g,
                ResultFmt_g => OutFmt_g,
                Round_g     => Round_g,
                Saturate_g  => Saturate_g,
                RoundReg_g  => "auto",
                SatReg_g    => "auto"
            )
            port map (
                Clk        => Clk,
                Rst        => Rst,
                In_Valid   => Valid_0,
                In_A       => Data_0,
                Out_Valid  => Out_Valid,
                Out_Result => Out_Data
            );

    end generate;

    g_none : if compareNoCase(Operation_g, "NONE") generate
        Out_Valid <= Valid_0;
        Out_Data  <= Data_0;
    end generate;

end architecture;
