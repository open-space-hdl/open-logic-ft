---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Multiply-accumulate unit of the serial FIR filters, from the input registers of the multiplier to the output.
-- The accumulator restarts with every result, so an upset does not stay in the pipeline.
--
-- Pipeline without protection, derived from olo_fix_fir_dec_ser_chtdm of Open Logic.
-- osh_fix_private_fir_ser_core contains one pipeline per copy of the registers and votes the outputs.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_string.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_private_fir_ser_pipe is
    generic (
        InFmt_g    : string;
        CoefFmt_g  : string;
        AccuFmt_g  : string;
        OutFmt_g   : string;
        Round_g    : string;
        Saturate_g : string;
        MultRegs_g : natural
    );
    port (
        -- Control Ports
        Clk        : in    std_logic;
        Rst        : in    std_logic;
        -- Input
        In_Tap     : in    std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Coef    : in    std_logic_vector(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);
        -- Accumulator control, MultRegs_g + 1 cycles after the related input
        Accu_First : in    std_logic;
        Accu_Last  : in    std_logic;
        -- Output
        Out_Valid  : out   std_logic;
        Out_Data   : out   std_logic_vector(fixFmtWidthFromString(OutFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_fir_ser_pipe is

    -- String to en_cl_fix
    constant InFmt_c   : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant CoefFmt_c : FixFormat_t := cl_fix_format_from_string(CoefFmt_g);
    constant AccuFmt_c : FixFormat_t := cl_fix_format_from_string(AccuFmt_g);
    constant MultFmt_c : FixFormat_t := cl_fix_mult_fmt(InFmt_c, CoefFmt_c);

    signal MultInTap    : std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
    signal MultInCoef   : std_logic_vector(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);
    signal MultOut_Data : std_logic_vector(cl_fix_width(MultFmt_c) - 1 downto 0);
    signal Accu         : std_logic_vector(cl_fix_width(AccuFmt_c) - 1 downto 0);
    signal AccuValid    : std_logic;

begin

    p_macc : process (Clk) is
        variable AccuIn_v : std_logic_vector(cl_fix_width(AccuFmt_c) - 1 downto 0);
    begin
        if rising_edge(Clk) then
            -- Input registers of the multiplier
            MultInTap  <= In_Tap;
            MultInCoef <= In_Coef;

            -- Accumulate
            if Accu_First = '1' then
                AccuIn_v := (others => '0');
            else
                AccuIn_v := Accu;
            end if;
            Accu <= cl_fix_add(MultOut_Data, MultFmt_c,
                               AccuIn_v, AccuFmt_c,
                               AccuFmt_c, Trunc_s, None_s);

            -- Capture when the last tap of a calculation is done
            AccuValid <= Accu_Last;

            -- Reset
            if Rst = '1' then
                AccuValid <= '0';
            end if;
        end if;
    end process;

    i_mult : entity work.osh_fix_mult_pipe
        generic map (
            AFmt_g      => InFmt_g,
            BFmt_g      => CoefFmt_g,
            ResultFmt_g => to_string(MultFmt_c),
            Round_g     => FixRound_Trunc_c,
            Saturate_g  => FixSaturate_None_c,
            OpRegs_g    => MultRegs_g,
            RoundReg_g  => "NO",
            SatReg_g    => "NO"
        )
        port map (
            Clk        => Clk,
            Rst        => Rst,
            In_A       => MultInTap,
            In_B       => MultInCoef,
            Out_Result => MultOut_Data
        );

    -- *** Output Resize (round + saturate accumulator to output format) ***
    i_resize : entity work.osh_fix_resize_pipe
        generic map (
            AFmt_g      => AccuFmt_g,
            ResultFmt_g => OutFmt_g,
            Round_g     => Round_g,
            Saturate_g  => Saturate_g,
            RoundReg_g  => "YES",
            SatReg_g    => "YES"
        )
        port map (
            Clk        => Clk,
            Rst        => Rst,
            In_Valid   => AccuValid,
            In_A       => Accu,
            Out_Valid  => Out_Valid,
            Out_Result => Out_Data
        );

end architecture;
