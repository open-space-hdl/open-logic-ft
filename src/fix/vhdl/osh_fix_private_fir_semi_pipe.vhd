---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Multiply-accumulate chain of the semi-parallel FIR filter, from the input registers of the multipliers to the output.
-- The accumulator restarts with every result, so an upset does not stay in the pipeline.
--
-- Pipeline without protection, derived from olo_fix_fir_dec_semi_chtdm of Open Logic.
-- osh_fix_private_fir_semi_core contains one pipeline per copy of the registers and votes the outputs.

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
entity osh_fix_private_fir_semi_pipe is
    generic (
        InFmt_g       : string;
        CoefFmt_g     : string;
        AccuFmt_g     : string;
        OutFmt_g      : string;
        Round_g       : string;
        Saturate_g    : string;
        Multipliers_g : positive;
        MultRegs_g    : natural
    );
    port (
        -- Control Ports
        Clk        : in    std_logic;
        Rst        : in    std_logic;
        -- Input, one element per multiplier
        In_Valid   : in    std_logic_vector(Multipliers_g - 1 downto 0);
        In_Tap     : in    std_logic_vector(Multipliers_g * fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Coef    : in    std_logic_vector(Multipliers_g * fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);
        -- Accumulator control
        Accu_Ena   : in    std_logic;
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
architecture rtl of osh_fix_private_fir_semi_pipe is

    constant AccuFmt_c   : FixFormat_t := cl_fix_format_from_string(AccuFmt_g);
    constant InWidth_c   : natural     := fixFmtWidthFromString(InFmt_g);
    constant CoefWidth_c : natural     := fixFmtWidthFromString(CoefFmt_g);

    subtype AccuData_t is std_logic_vector(cl_fix_width(AccuFmt_c) - 1 downto 0);

    type AccuData_a is array (natural range <>) of AccuData_t;

    signal AccuChain : AccuData_a(0 to Multipliers_g);
    signal Accu      : AccuData_t;
    signal AccuValid : std_logic;

begin

    -- *** Spatial MACC-Chain ***
    AccuChain(0) <= (others => '0');

    g_mac : for i in 0 to Multipliers_g - 1 generate

        i_madd : entity work.osh_fix_madd_pipe
            generic map (
                AFmt_g        => InFmt_g,
                BFmt_g        => CoefFmt_g,
                AddChainFmt_g => AccuFmt_g,
                MultRegs_g    => MultRegs_g
            )
            port map (
                Clk        => Clk,
                Rst        => Rst,
                InAC_Valid => In_Valid(i),
                InA_Data   => In_Tap((i + 1) * InWidth_c - 1 downto i * InWidth_c),
                InB_Valid  => In_Valid(i),
                InB_Data   => In_Coef((i + 1) * CoefWidth_c - 1 downto i * CoefWidth_c),
                MaccIn     => AccuChain(i),
                Out_Data   => AccuChain(i + 1)
            );

    end generate;

    -- *** Temporal Accumulation of the Spatial MACC-Chain Output ***
    p_accu : process (Clk) is
    begin
        if rising_edge(Clk) then
            AccuValid <= '0';
            if Accu_Ena = '1' then
                if Accu_First = '1' then
                    Accu <= AccuChain(Multipliers_g);
                else
                    Accu <= cl_fix_add(Accu, AccuFmt_c,
                                       AccuChain(Multipliers_g), AccuFmt_c,
                                       AccuFmt_c, Trunc_s, None_s);
                end if;
                AccuValid <= Accu_Last;
            end if;

            -- Reset
            if Rst = '1' then
                AccuValid <= '0';
            end if;
        end if;
    end process;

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
