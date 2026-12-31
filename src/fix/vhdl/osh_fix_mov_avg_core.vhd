---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a moving average.
--
-- Documentation: doc/fix/osh_fix_mov_avg.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_mov_avg of Open Logic.
-- Wrappers:
--   osh_fix_mov_avg                  plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_mov_avg_dtmr             ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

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
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_mov_avg_core is
    generic (
        -- Channels
        Channels_g        : positive   := 1;
        InFmt_g           : string;
        OutFmt_g          : string;
        Taps_g            : positive;
        GainCorrCoefFmt_g : string     := "(0, 1, 16)";
        GainCorrDataFmt_g : string     := "AUTO";
        GainCorrType_g    : string     := "EXACT";
        Round_g           : string     := FixRound_Trunc_c;
        Saturate_g        : string     := FixSaturate_Warn_c;
        RoundReg_g        : string     := "YES";
        SatReg_g          : string     := "YES";
        RamBehavior_g     : string     := "RBW";
        RamStyle_g        : string     := "auto";
        Resource_g        : string     := "AUTO";
        Tmr_g             : tmr_mode_t := TmrNone_c;
        RamTmr_g          : boolean    := true  -- Only used for TmrDistributed_c
    -- Formats / Round / Saturate
    -- Registers
    -- Resource control generics
    );
    port (
        -- Control Ports
        Clk        : in    std_logic             := '0';
        Rst        : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        -- Input
        In_Valid   : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Data    : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Last    : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        -- Output
        Out_Valid  : out   tmr_sl_t(Tmr_g'range);
        Out_Result : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);
        Out_Last   : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_mov_avg_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c      : string      := "osh_fix_mov_avg";
    constant AddBits_c         : integer     := log2ceil(Taps_g);
    constant OutFmt_c          : FixFormat_t := cl_fix_format_from_string(OutFmt_g);
    constant InFmt_c           : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant DiffFmt_c         : FixFormat_t := cl_fix_sub_fmt(InFmt_c, InFmt_c);
    constant MovSumFmt_c       : FixFormat_t := (InFmt_c.S, InFmt_c.I + AddBits_c, InFmt_c.F);
    constant GainCorrCoefFmt_c : FixFormat_t := cl_fix_format_from_string(GainCorrCoefFmt_g);
    constant GainCorrDataFmt_c : FixFormat_t := choose(compareNoCase(GainCorrDataFmt_g, "AUTO"),
                                                       (OutFmt_c.S, InFmt_c.I, OutFmt_c.F + 3),
                                                       fixFmtFromStringTolerant(GainCorrDataFmt_g));
    constant ShiftFmt_c        : FixFormat_t := cl_fix_shift_fmt(MovSumFmt_c, -AddBits_c);

    constant Gc_c    : real                                                           := 2.0**real(AddBits_c)/real(Taps_g);
    constant GcFix_c : std_logic_vector(cl_fix_width(GainCorrCoefFmt_c) - 1 downto 0) := cl_fix_from_real(Gc_c, GainCorrCoefFmt_c);

    -- Two Process Method
    type TwoProcess_r is record
        Valid    : std_logic_vector(0 to 2);
        Data_0   : std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        Diff_1   : std_logic_vector(cl_fix_width(DiffFmt_c) - 1 downto 0);
        Sum_2    : std_logic_vector(cl_fix_width(MovSumFmt_c) - 1 downto 0);
        OutChCnt : natural range 0 to Channels_g - 1;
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
            Valid    => tmrVote(Regs(0).Valid, Regs(1).Valid, Regs(2).Valid),
            Data_0   => tmrVote(Regs(0).Data_0, Regs(1).Data_0, Regs(2).Data_0),
            Diff_1   => tmrVote(Regs(0).Diff_1, Regs(1).Diff_1, Regs(2).Diff_1),
            Sum_2    => tmrVote(Regs(0).Sum_2, Regs(1).Sum_2, Regs(2).Sum_2),
            OutChCnt => tmrVote(Regs(0).OutChCnt, Regs(1).OutChCnt, Regs(2).OutChCnt)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Instantiation Signals
    signal Del_Data  : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
    signal SumDel    : tmr_slv_t(Tmr_g'range)(cl_fix_width(MovSumFmt_c) - 1 downto 0);
    signal Res_Valid : tmr_sl_t(Tmr_g'range);
    signal DelVld    : tmr_sl_t(Tmr_g'range);
    signal SumDelVld : tmr_sl_t(Tmr_g'range);

    -- Registers that drive an instance
    signal Data_0 : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
    signal Sum_2  : tmr_slv_t(Tmr_g'range)(cl_fix_width(MovSumFmt_c) - 1 downto 0);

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
        report "osh_fix_mov_avg_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
    assert compareNoCase(GainCorrType_g, "EXACT") or compareNoCase(GainCorrType_g, "SHIFT") or compareNoCase(GainCorrType_g, "NONE")
        report errorMessage(EntityName_c, "Invalid value for GainCorrType_g")
        severity error;
    -- synthesis translate_on

    -- synthesis translate_off
    assert GainCorrCoefFmt_c.S = 0 and GainCorrCoefFmt_c.I = 1
        report errorMessage(EntityName_c, "GainCorrCoefFmt_g must be a (0,1,x) format")
        severity error;
    -- synthesis translate_on

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Proceess ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            -- *** Hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Stage 0 - Input Register ***
            v.Data_0   := In_Data(copy);
            v.Valid(0) := In_Valid(copy);

            -- *** Stage 1 - Calculate Difference ***
            v.Diff_1   := cl_fix_sub(c.Data_0, InFmt_c, Del_Data(copy), InFmt_c, DiffFmt_c);
            v.Valid(1) := c.Valid(0);

            -- *** Stage 2 - Calculate Moving Sum ***
            -- SumDel is the previous sum of the same channel (equal to r.Sum_2 for Channels_g=1)
            if c.Valid(1) = '1' then
                v.Sum_2 := cl_fix_add(c.Diff_1, DiffFmt_c, SumDel(copy), MovSumFmt_c, MovSumFmt_c);
            end if;
            v.Valid(2) := c.Valid(1);

            -- *** Output Channel Counter (for Out_Last) ***
            if Channels_g > 1 and Res_Valid(copy) = '1' then
                if c.OutChCnt = Channels_g - 1 then
                    v.OutChCnt := 0;
                else
                    v.OutChCnt := c.OutChCnt + 1;
                end if;
            end if;

            -- *** Assign Signal ***
            r_next(copy) <= v;
        end process;

        -- *** Output Assignment ***
        -- For Channels_g=1, every sample is the last one of its TDM group (Out_Last constantly high)
        Out_Valid(copy) <= Res_Valid(copy);
        Out_Last(copy)  <= '1' when Channels_g = 1 else
                           '1' when r_vote(copy).OutChCnt = Channels_g - 1 else
                           '0';

        -- *** Input TDM Validation ***
        -- synthesis translate_off
        g_tdm_check : if Channels_g > 1 generate

            p_assert_in : process (Clk) is
                variable ChCnt_v : natural range 0 to Channels_g - 1;
            begin
                if rising_edge(Clk) then
                    if Rst(copy) = '1' then
                        ChCnt_v := 0;
                    elsif In_Valid(copy) = '1' then
                        -- Only report if In_Last is asserted when NOT expected
                        if In_Last(copy) = '1' then
                            assert ChCnt_v = Channels_g - 1
                                report errorMessage(EntityName_c, "In_Last asserted at channel index " & integer'image(ChCnt_v) &
                                       " but expected at " & integer'image(Channels_g - 1))
                                severity error;
                        end if;

                        if ChCnt_v = Channels_g - 1 then
                            ChCnt_v := 0;
                        else
                            ChCnt_v := ChCnt_v + 1;
                        end if;
                    end if;
                end if;
            end process;

        end generate;

        -- synthesis translate_on

        -- *** Component Instantiations ***
        DelVld(copy)    <= r_vote(copy).Valid(0);
        SumDelVld(copy) <= r_vote(copy).Valid(1);

        Data_0(copy) <= r_vote(copy).Data_0;

        Sum_2(copy) <= r_vote(copy).Sum_2;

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
                    r(i).Valid    <= (others => '0');
                    r(i).Sum_2    <= (others => '0');
                    r(i).OutChCnt <= 0;
                end if;
            end if;
        end process;

    end generate;

    -- Delay
    i_del : entity work.osh_base_delay_core
        generic map (
            Width_g       => In_Data(0)'length,
            Delay_g       => Taps_g * Channels_g,
            RstState_g    => True,
            Resource_g    => Resource_g,
            RamBehavior_g => RamBehavior_g,
            RamStyle_g    => RamStyle_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk      => Clk,
            Rst      => Rst,
            In_Valid => DelVld,
            In_Data  => Data_0,
            Out_Data => Del_Data
        );

    -- Sum Delay (per channel sum storage)
    -- .. Pushed when a new sum is calculated, hence the output is the sum of the same channel. For
    -- .. Channels_g=1 the delay is zero (wiring only).
    i_sum_del : entity work.osh_base_delay_core
        generic map (
            Width_g       => cl_fix_width(MovSumFmt_c),
            Delay_g       => Channels_g - 1,
            RstState_g    => True,
            Resource_g    => Resource_g,
            RamBehavior_g => RamBehavior_g,
            RamStyle_g    => RamStyle_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk      => Clk,
            Rst      => Rst,
            In_Valid => SumDelVld,
            In_Data  => Sum_2,
            Out_Data => SumDel
        );

    -- Output Resize
    g_none : if compareNoCase(GainCorrType_g, "NONE") generate
        signal SumVld : tmr_sl_t(Tmr_g'range);
    begin

        g_copy : for copy in Tmr_g'range generate

            SumVld(copy) <= r_vote(copy).Valid(2);

        end generate;

        i_resize_none : entity work.osh_fix_resize_core
            generic map (
                AFmt_g      => to_string(MovSumFmt_c),
                ResultFmt_g => OutFmt_g,
                Round_g     => Round_g,
                Saturate_g  => Saturate_g,
                RoundReg_g  => RoundReg_g,
                SatReg_g    => SatReg_g,
                Tmr_g       => Tmr_g
            )
            port map (
                Clk        => Clk,
                Rst        => Rst,
                In_Valid   => SumVld,
                In_A       => Sum_2,
                Out_Valid  => Res_Valid,
                Out_Result => Out_Result
            );

    end generate;

    -- Output Shift
    g_shift : if compareNoCase(GainCorrType_g, "SHIFT") or (isPower2(Taps_g) and compareNoCase(GainCorrType_g, "EXACT")) generate
        signal Shifted : tmr_slv_t(Tmr_g'range)(cl_fix_width(ShiftFmt_c) - 1 downto 0);
        signal SumVld  : tmr_sl_t(Tmr_g'range);
    begin

        g_copy : for copy in Tmr_g'range generate

            SumVld(copy) <= r_vote(copy).Valid(2);
            -- No register required for shifting (wiring only)
            Shifted(copy) <= cl_fix_shift(r_vote(copy).Sum_2, MovSumFmt_c, -AddBits_c, ShiftFmt_c);

        end generate;

        i_resize_shift : entity work.osh_fix_resize_core
            generic map (
                AFmt_g      => to_string(ShiftFmt_c),
                ResultFmt_g => OutFmt_g,
                Round_g     => Round_g,
                Saturate_g  => Saturate_g,
                RoundReg_g  => RoundReg_g,
                SatReg_g    => SatReg_g,
                Tmr_g       => Tmr_g
            )
            port map (
                Clk        => Clk,
                Rst        => Rst,
                In_Valid   => SumVld,
                In_A       => Shifted,
                Out_Valid  => Res_Valid,
                Out_Result => Out_Result
            );

    end generate;

    -- Output Gain Correction
    g_gain_corr : if compareNoCase(GainCorrType_g, "EXACT") and not isPower2(Taps_g) generate
        signal Shifted : tmr_slv_t(Tmr_g'range)(cl_fix_width(GainCorrDataFmt_c) - 1 downto 0);
        signal GcCoef  : tmr_slv_t(Tmr_g'range)(cl_fix_width(GainCorrCoefFmt_c) - 1 downto 0);
        signal SumVld  : tmr_sl_t(Tmr_g'range);
    begin

        g_copy : for copy in Tmr_g'range generate

            SumVld(copy) <= r_vote(copy).Valid(2);
            GcCoef(copy) <= GcFix_c;

            -- No register required for shifting (wiring only)
            Shifted(copy) <= cl_fix_shift(r_vote(copy).Sum_2, MovSumFmt_c, -AddBits_c, GainCorrDataFmt_c, Trunc_s, Warn_s);

        end generate;

        i_gc : entity work.osh_fix_mult_core
            generic map (
                AFmt_g      => to_string(GainCorrDataFmt_c),
                BFmt_g      => to_string(GainCorrCoefFmt_c),
                ResultFmt_g => OutFmt_g,
                Round_g     => Round_g,
                Saturate_g  => Saturate_g,
                RoundReg_g  => RoundReg_g,
                SatReg_g    => SatReg_g,
                Tmr_g       => Tmr_g
            )
            port map (
                Clk        => Clk,
                Rst        => Rst,
                In_Valid   => SumVld,
                In_A       => Shifted,
                In_B       => GcCoef,
                Out_Valid  => Res_Valid,
                Out_Result => Out_Result
            );

    end generate;

end architecture;
