---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements complex addtion/subtraction.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/fix/olo_fix_cplx_addsub.md
--
-- Pipeline without protection, derived from olo_fix_cplx_addsub.
-- osh_fix_cplx_addsub_core contains one pipeline per copy of the registers and votes the outputs.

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
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity Declaration
---------------------------------------------------------------------------------------------------

entity osh_fix_cplx_addsub_pipe is
    generic (
        -- Formats / Round / Saturate
        AFmt_g       : string;
        BFmt_g       : string;
        ResultFmt_g  : string;
        Round_g      : string  := FixRound_Trunc_c;
        Saturate_g   : string  := FixSaturate_Warn_c;
        IqHandling_g : string  := "Parallel";
        Operation_g  : string  := "Add";
        -- Registers
        OpRegs_g     : natural := 1;
        RoundReg_g   : string  := "YES";
        SatReg_g     : string  := "YES"
    );
    port (
        -- Control Ports
        Clk         : in    std_logic;
        Rst         : in    std_logic;
        -- Input
        In_Valid    : in    std_logic := '1';
        InA_I       : in    std_logic_vector(fixFmtWidthFromString(AFmt_g) - 1 downto 0);
        InA_Q       : in    std_logic_vector(fixFmtWidthFromString(AFmt_g) - 1 downto 0);
        InA_IQ      : in    std_logic_vector(fixFmtWidthFromString(AFmt_g) - 1 downto 0);
        InB_I       : in    std_logic_vector(fixFmtWidthFromString(BFmt_g) - 1 downto 0);
        InB_Q       : in    std_logic_vector(fixFmtWidthFromString(BFmt_g) - 1 downto 0);
        InB_IQ      : in    std_logic_vector(fixFmtWidthFromString(BFmt_g) - 1 downto 0);
        In_Last     : in    std_logic := '0';
        -- Output
        Out_Valid   : out   std_logic;
        Out_I       : out   std_logic_vector(fixFmtWidthFromString(ResultFmt_g) - 1 downto 0);
        Out_Q       : out   std_logic_vector(fixFmtWidthFromString(ResultFmt_g) - 1 downto 0);
        Out_IQ      : out   std_logic_vector(fixFmtWidthFromString(ResultFmt_g) - 1 downto 0);
        Out_Last    : out   std_logic
    );
end entity;

architecture rtl of osh_fix_cplx_addsub_pipe is

    constant EntityName_c : string := "osh_fix_cplx_addsub";

    -- Calculate Latency
    constant Latency_c : natural := OpRegs_g +
                                    choose(compareNoCase(RoundReg_g, "YES"), 1, 0) +
                                    choose(compareNoCase(SatReg_g, "YES"), 1, 0);

    constant IsAdd_c : boolean := compareNoCase(Operation_g, "Add");

begin

    -- Assertions
    -- synthesis translate_off
    assert compareNoCase(Operation_g, "Add") or compareNoCase(Operation_g, "Sub")
        report errorMessage(EntityName_c, "Invalid Operation_g: " & Operation_g)
        severity error;
    assert compareNoCase(IqHandling_g, "Parallel") or compareNoCase(IqHandling_g, "TDM")
        report errorMessage(EntityName_c, "Invalid IqHandling_g: " & IqHandling_g)
        severity error;
    -- synthesis translate_on

    -- Parallel Component Handling
    g_parallel : if compareNoCase(IqHandling_g, "Parallel") generate

        g_add : if IsAdd_c generate

            i_i : entity work.osh_fix_add_pipe
                generic map (
                    AFmt_g      => AFmt_g,
                    BFmt_g      => BFmt_g,
                    ResultFmt_g => ResultFmt_g,
                    Round_g     => Round_g,
                    Saturate_g  => Saturate_g,
                    OpRegs_g    => OpRegs_g,
                    RoundReg_g  => RoundReg_g,
                    SatReg_g    => SatReg_g
                )
                port map (
                    Clk         => Clk,
                    Rst         => Rst,
                    In_Valid    => In_Valid,
                    In_A        => InA_I,
                    In_B        => InB_I,
                    Out_Valid   => Out_Valid,
                    Out_Result  => Out_I
                );

            i_q : entity work.osh_fix_add_pipe
                generic map (
                    AFmt_g      => AFmt_g,
                    BFmt_g      => BFmt_g,
                    ResultFmt_g => ResultFmt_g,
                    Round_g     => Round_g,
                    Saturate_g  => Saturate_g,
                    OpRegs_g    => OpRegs_g,
                    RoundReg_g  => RoundReg_g,
                    SatReg_g    => SatReg_g
                )
                port map (
                    Clk         => Clk,
                    Rst         => Rst,
                    In_Valid    => In_Valid,
                    In_A        => InA_Q,
                    In_B        => InB_Q,
                    Out_Valid   => open,
                    Out_Result  => Out_Q
                );

        end generate;

        g_sub : if not IsAdd_c generate

            i_i : entity work.osh_fix_sub_pipe
                generic map (
                    AFmt_g      => AFmt_g,
                    BFmt_g      => BFmt_g,
                    ResultFmt_g => ResultFmt_g,
                    Round_g     => Round_g,
                    Saturate_g  => Saturate_g,
                    OpRegs_g    => OpRegs_g,
                    RoundReg_g  => RoundReg_g,
                    SatReg_g    => SatReg_g
                )
                port map (
                    Clk         => Clk,
                    Rst         => Rst,
                    In_Valid    => In_Valid,
                    In_A        => InA_I,
                    In_B        => InB_I,
                    Out_Valid   => Out_Valid,
                    Out_Result  => Out_I
                );

            i_q : entity work.osh_fix_sub_pipe
                generic map (
                    AFmt_g      => AFmt_g,
                    BFmt_g      => BFmt_g,
                    ResultFmt_g => ResultFmt_g,
                    Round_g     => Round_g,
                    Saturate_g  => Saturate_g,
                    OpRegs_g    => OpRegs_g,
                    RoundReg_g  => RoundReg_g,
                    SatReg_g    => SatReg_g
                )
                port map (
                    Clk         => Clk,
                    Rst         => Rst,
                    In_Valid    => In_Valid,
                    In_A        => InA_Q,
                    In_B        => InB_Q,
                    Out_Valid   => open,
                    Out_Result  => Out_Q
                );

        end generate;

    end generate;

    -- TDM Component Handling
    g_tdm : if compareNoCase(IqHandling_g, "TDM") generate

        g_add : if IsAdd_c generate

            i_iq : entity work.osh_fix_add_pipe
                generic map (
                    AFmt_g      => AFmt_g,
                    BFmt_g      => BFmt_g,
                    ResultFmt_g => ResultFmt_g,
                    Round_g     => Round_g,
                    Saturate_g  => Saturate_g,
                    OpRegs_g    => OpRegs_g,
                    RoundReg_g  => RoundReg_g,
                    SatReg_g    => SatReg_g
                )
                port map (
                    Clk         => Clk,
                    Rst         => Rst,
                    In_Valid    => In_Valid,
                    In_A        => InA_IQ,
                    In_B        => InB_IQ,
                    Out_Valid   => Out_Valid,
                    Out_Result  => Out_IQ
                );

        end generate;

        g_sub : if not IsAdd_c generate

            i_iq : entity work.osh_fix_sub_pipe
                generic map (
                    AFmt_g      => AFmt_g,
                    BFmt_g      => BFmt_g,
                    ResultFmt_g => ResultFmt_g,
                    Round_g     => Round_g,
                    Saturate_g  => Saturate_g,
                    OpRegs_g    => OpRegs_g,
                    RoundReg_g  => RoundReg_g,
                    SatReg_g    => SatReg_g
                )
                port map (
                    Clk         => Clk,
                    Rst         => Rst,
                    In_Valid    => In_Valid,
                    In_A        => InA_IQ,
                    In_B        => InB_IQ,
                    Out_Valid   => Out_Valid,
                    Out_Result  => Out_IQ
                );

        end generate;

    end generate;

    -- Last Signal Handling
    i_last : entity work.osh_base_delay_core
        generic map (
            Width_g    => 1,
            Delay_g    => Latency_c,
            Resource_g => "SRL",
            RstState_g => true
        )
        port map (
            Clk            => Clk,
            Rst(0)         => Rst,
            In_Data(0)(0)  => In_Last,
            In_Valid(0)    => '1',
            Out_Data(0)(0) => Out_Last
        );

end architecture;
