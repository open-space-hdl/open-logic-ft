---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a direct digital synthesizer (DDS) with complex output (sine and cosine)
-- for one or more TDM channels. Phase step and phase offset are taken from TDM inputs.
--
-- Documentation: doc/fix/osh_fix_dds.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_dds of Open Logic.
-- Wrappers:
--   osh_fix_dds                      plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_dds_dtmr                 ports with suffix _0/_1/_2, distributed TMR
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
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_dds_core is
    generic (
        -- Configuration
        Channels_g         : positive   := 1;
        PhaseFmt_g         : string;
        OutFmt_g           : string;
        Round_g            : string     := FixRound_NonSymPos_c;
        SinMemStyle_g      : string     := "auto";
        DelayResource_g    : string     := "AUTO";
        DelayRamBehavior_g : string     := "RBW";
        DelayRamStyle_g    : string     := "auto";
        Tmr_g              : tmr_mode_t := TmrNone_c;
        RamTmr_g           : boolean    := true  -- Only used for TmrDistributed_c
    -- Formats
    -- Round
    -- Resource control
    );
    port (
        -- Control Ports
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid       : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_PhaseStep   : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(PhaseFmt_g) - 1 downto 0);
        In_PhaseOffset : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(PhaseFmt_g) - 1 downto 0);
        In_Restart     : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        -- Output
        Out_Valid      : out   tmr_sl_t(Tmr_g'range);
        Out_Sin        : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);
        Out_Cos        : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);
        Out_Last       : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_dds_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c : string      := "osh_fix_dds";
    constant PhaseFmt_c   : FixFormat_t := cl_fix_format_from_string(PhaseFmt_g);
    constant OutFmt_c     : FixFormat_t := cl_fix_format_from_string(OutFmt_g);

    -- The phase is rounded to three fractional bits more than the output before it is applied to
    -- osh_fix_sin. This keeps the error caused by phase quantization below half an LSB.
    constant SinPhaseFmt_c : FixFormat_t := (0, 0, work.osh_base_pkg_math.min(PhaseFmt_c.F, OutFmt_c.F + 3));

    -- Types
    subtype Phase_t is std_logic_vector(cl_fix_width(PhaseFmt_c) - 1 downto 0);

    -- Two Process Method
    type TwoProcess_r is record
        Valid_0    : std_logic;
        Accu_0     : Phase_t;
        Phase_0    : Phase_t;
        Valid_1    : std_logic;
        SinPhase_1 : std_logic_vector(cl_fix_width(SinPhaseFmt_c) - 1 downto 0);
        OutCnt     : integer range 0 to Channels_g - 1;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Valid_0    => tmrVote(Regs(0).Valid_0, Regs(1).Valid_0, Regs(2).Valid_0),
            Accu_0     => tmrVote(Regs(0).Accu_0, Regs(1).Accu_0, Regs(2).Accu_0),
            Phase_0    => tmrVote(Regs(0).Phase_0, Regs(1).Phase_0, Regs(2).Phase_0),
            Valid_1    => tmrVote(Regs(0).Valid_1, Regs(1).Valid_1, Regs(2).Valid_1),
            SinPhase_1 => tmrVote(Regs(0).SinPhase_1, Regs(1).SinPhase_1, Regs(2).SinPhase_1),
            OutCnt     => tmrVote(Regs(0).OutCnt, Regs(1).OutCnt, Regs(2).OutCnt)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Signals
    signal AccuStored : tmr_slv_t(Tmr_g'range)(cl_fix_width(PhaseFmt_c) - 1 downto 0);
    signal SinValid   : tmr_sl_t(Tmr_g'range);

    -- Registers that drive an instance
    signal Accu_0     : tmr_slv_t(Tmr_g'range)(cl_fix_width(PhaseFmt_c) - 1 downto 0);
    signal Valid_1    : tmr_sl_t(Tmr_g'range);
    signal SinPhase_1 : tmr_slv_t(Tmr_g'range)(cl_fix_width(SinPhaseFmt_c) - 1 downto 0);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
    attribute preserve of r                   : signal is Keep_c;
    attribute dont_merge of r                 : signal is Keep_c;
    attribute syn_preserve of r               : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next      : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_fix_dds_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    -- synthesis translate_off
    assert PhaseFmt_c.S = 0 and PhaseFmt_c.I = 0
        report errorMessage(EntityName_c, "PhaseFmt_g must be of the form (0, 0, N), got " & PhaseFmt_g)
        severity error;
    -- synthesis translate_on

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v      : TwoProcess_r;
            variable AccuCur_v : Phase_t;
        begin
            -- *** Hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Accumulator Restart ***
            if In_Restart(copy) = '1' then
                AccuCur_v := (others => '0');
            else
                AccuCur_v := AccuStored(copy);
            end if;

            -- *** Stage 0: Phase Accumulation ***
            -- Both adders wrap, which implements the modulo one rotation behavior of the phase.
            v.Valid_0 := In_Valid(copy);
            if In_Valid(copy) = '1' then
                v.Accu_0  := cl_fix_add(AccuCur_v, PhaseFmt_c, In_PhaseStep(copy), PhaseFmt_c,
                                        PhaseFmt_c, Trunc_s, None_s);
                v.Phase_0 := cl_fix_add(AccuCur_v, PhaseFmt_c, In_PhaseOffset(copy), PhaseFmt_c,
                                        PhaseFmt_c, Trunc_s, None_s);
            end if;

            -- *** Stage 1: Phase Rounding ***
            -- Rounding up to one rotation wraps to zero, which is correct for a phase.
            v.Valid_1    := c.Valid_0;
            v.SinPhase_1 := cl_fix_resize(c.Phase_0, PhaseFmt_c, SinPhaseFmt_c, NonSymPos_s, None_s);

            -- *** Output Channel Counter ***
            if SinValid(copy) = '1' then
                if c.OutCnt = Channels_g - 1 then
                    v.OutCnt := 0;
                else
                    v.OutCnt := c.OutCnt + 1;
                end if;
            end if;

            -- *** Assign Signal ***
            r_next(copy) <= v;
        end process;

        -- *** Outputs ***
        Out_Valid(copy) <= SinValid(copy);
        Out_Last(copy)  <= '1' when r_vote(copy).OutCnt = Channels_g - 1 else '0';

        -- *** Component Instantiations ***
        Accu_0(copy) <= r_vote(copy).Accu_0;

        Valid_1(copy)    <= r_vote(copy).Valid_1;
        SinPhase_1(copy) <= r_vote(copy).SinPhase_1;

    end generate;

    -- *** Sequential Process ***
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);

                -- Reset
                if Rst(Src_c) = '1' then
                    r(i).Valid_0 <= '0';
                    r(i).Accu_0  <= (others => '0');
                    r(i).Valid_1 <= '0';
                    r(i).OutCnt  <= 0;
                end if;
            end if;
        end process;

    end generate;

    -- Accumulator storage. Together with the accumulator register (r.Accu_0) it forms a delay of
    -- Channels_g samples. After reset, zeros are returned for all channels.
    i_accu : entity work.osh_base_delay_core
        generic map (
            Width_g       => cl_fix_width(PhaseFmt_c),
            Delay_g       => Channels_g - 1,
            Resource_g    => DelayResource_g,
            RstState_g    => true,
            RamBehavior_g => DelayRamBehavior_g,
            RamStyle_g    => DelayRamStyle_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk      => Clk,
            Rst      => Rst,
            In_Data  => Accu_0,
            In_Valid => In_Valid,
            Out_Data => AccuStored
        );

    -- Sine and cosine calculation
    i_sin : entity work.osh_fix_sin_core
        generic map (
            OutFmt_g    => OutFmt_g,
            InFmt_g     => to_string(SinPhaseFmt_c),
            CosOutput_g => true,
            MemStyle_g  => SinMemStyle_g,
            Round_g     => Round_g,
            Saturate_g  => FixSaturate_None_c,
            Tmr_g       => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Valid  => Valid_1,
            In_Data   => SinPhase_1,
            Out_Valid => SinValid,
            Out_Sin   => Out_Sin,
            Out_Cos   => Out_Cos
        );

end architecture;
