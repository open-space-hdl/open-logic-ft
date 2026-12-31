---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a CIC interpolator for one or multiple channels. The input is received
-- time-division multiplexed (TDM), the output is produced with all channels in parallel.
--
-- Documentation: doc/fix/osh_fix_cic_intp_tdm_par.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_cic_intp_tdm_par of Open Logic.
-- Wrappers:
--   osh_fix_cic_intp_tdm_par         plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_cic_intp_tdm_par_dtmr    ports with suffix _0/_1/_2, distributed TMR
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
    use work.osh_base_pkg_array.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_cic_intp_tdm_par_core is
    generic (
        Channels_g        : positive   := 1;
        Order_g           : positive range 2 to 32;
        Ratio_g           : positive;
        FixedRatio_g      : boolean    := true;
        DiffDelay_g       : positive   := 1;
        InFmt_g           : string;
        OutFmt_g          : string;
        GainCorrCoefFmt_g : string     := "(0,1,16)";
        Round_g           : string     := FixRound_NonSymPos_c;
        Saturate_g        : string     := FixSaturate_Warn_c;
        RamBehavior_g     : string     := "RBW";
        RamStyle_g        : string     := "auto";
        Resource_g        : string     := "AUTO";
        Tmr_g             : tmr_mode_t := TmrNone_c;
        RamTmr_g          : boolean    := true  -- Only used for TmrDistributed_c
    -- Resource control generics
    );
    port (
        -- Control Signals
        Clk          : in    std_logic;
        Rst          : in    tmr_sl_t(Tmr_g'range);

        -- Configuration (only change when in reset!)
        Cfg_Ratio    : in    tmr_slv_t(Tmr_g'range)(log2ceil(Ratio_g) - 1 downto 0);
        Cfg_Shift    : in    tmr_slv_t(Tmr_g'range)(7 downto 0);
        Cfg_GainCorr : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromStringTolerant(GainCorrCoefFmt_g) - 1 downto 0);

        -- Input
        In_Valid     : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready     : out   tmr_sl_t(Tmr_g'range);
        In_Data      : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Last      : in    tmr_sl_t(Tmr_g'range) := (others => '0');

        -- Output
        Out_Valid    : out   tmr_sl_t(Tmr_g'range);
        Out_Data     : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g)*Channels_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_cic_intp_tdm_par_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c : string := "osh_fix_cic_intp_tdm_par";

    -- Formats
    constant InFmt_c           : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant OutFmt_c          : FixFormat_t := cl_fix_format_from_string(OutFmt_g);
    constant GainCorrCoefFmt_c : FixFormat_t := fixFmtFromStringTolerant(GainCorrCoefFmt_g);
    constant GainCorrOn_c      : boolean     := not compareNoCase(GainCorrCoefFmt_g, "NONE");

    -- CIC gain (for the maximum ratio)
    constant MaxCicGain_c    : real    := (real(Ratio_g)*real(DiffDelay_g))**real(Order_g) / real(Ratio_g);
    constant MaxCicAddBits_c : integer := log2ceil(MaxCicGain_c-0.1);
    -- ... WORKAROUND: Vivado does real calculations imprecisely. With the -0.1, wrong results are avoided.
    constant MaxShift_c      : integer := MaxCicAddBits_c;
    constant SftSelBits_c    : natural := log2ceil(max(MaxShift_c, 1) + 1);

    -- Number of comb and integrator stages (one of each is replaced by running sum and sample and hold)
    constant Stages_c : positive := Order_g - 1;

    -- Internal Formats
    -- .. Gain correction is applied at the input. One additional integer bit is required because the gain correction
    --    factor is in the range 1.0 ... 2.0.
    constant GcOutFmt_c : FixFormat_t := (InFmt_c.S, InFmt_c.I + 1,
                                          work.osh_base_pkg_math.min(OutFmt_c.F + 2, InFmt_c.F + GainCorrCoefFmt_c.F));
    constant CicInFmt_c : FixFormat_t := choose(GainCorrOn_c, GcOutFmt_c, InFmt_c);
    -- .. Order_g-1 comb stages followed by a running sum over DiffDelay_g samples (replaces the last comb, see doc)
    constant DiffFmt_c  : FixFormat_t := (1, CicInFmt_c.I + Order_g - 1, CicInFmt_c.F);
    constant HoldFmt_c  : FixFormat_t := (1, DiffFmt_c.I + log2ceil(DiffDelay_g), CicInFmt_c.F);
    constant AccuFmt_c  : FixFormat_t := (CicInFmt_c.S, CicInFmt_c.I + MaxCicAddBits_c, CicInFmt_c.F);
    constant SftFmt_c   : FixFormat_t := (CicInFmt_c.S, CicInFmt_c.I, CicInFmt_c.F + MaxShift_c);
    constant RealGc_c   : real        := 2.0**real(MaxCicAddBits_c)/MaxCicGain_c;

    constant FixedGc_c : std_logic_vector(cl_fix_width(GainCorrCoefFmt_c) - 1 downto 0) :=
        cl_fix_from_real(RealGc_c, GainCorrCoefFmt_c);

    -- For fixed ratio with a power-of-two CIC gain, the gain correction coefficient is exactly 1.0 and the
    -- multiplier can be omitted. The gain R^(N-1)*D^N is a power of two if and only if R and D are powers of two.
    constant InOperation_c : string := choose(not GainCorrOn_c, "NONE", choose(FixedRatio_g and isPower2(Ratio_g) and isPower2(DiffDelay_g), "RESIZE", "MULT"));

    -- Widths
    constant AccuWidth_c : positive := cl_fix_width(AccuFmt_c);
    constant OutWidth_c  : positive := cl_fix_width(OutFmt_c);

    -- Types
    type AccuStage_t is array (natural range <>) of std_logic_vector(AccuWidth_c-1 downto 0);
    type Accus_t is array (natural range <>) of AccuStage_t(0 to Channels_g-1);
    type Diff_t is array (natural range <>) of std_logic_vector(cl_fix_width(DiffFmt_c)-1 downto 0);

    -- Two Process Method
    type TwoProcess_r is record
        -- Configuration Registers
        Ratio    : std_logic_vector(log2ceil(Ratio_g) - 1 downto 0);
        SftSel   : std_logic_vector(SftSelBits_c - 1 downto 0);
        -- Input Handshaking
        InRdy    : std_logic;
        InChCnt  : natural range 0 to Channels_g-1;
        FrameCnt : natural range 0 to Ratio_g-1;
        VldDiff  : std_logic_vector(1 to Stages_c);
        DiffVal  : Diff_t(1 to Stages_c);
        -- Running Sum
        VldSum   : std_logic;
        SumVal   : std_logic_vector(cl_fix_width(HoldFmt_c)-1 downto 0);
        -- Sample and Hold
        HoldCnt  : natural range 0 to Ratio_g-1;
        -- Accu Section
        VldAccu  : std_logic_vector(0 to Stages_c);
        Accu     : Accus_t(1 to Stages_c);
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Diff_t) return Diff_t is
        variable Result_v : Diff_t(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : AccuStage_t) return AccuStage_t is
        variable Result_v : AccuStage_t(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Accus_t) return Accus_t is
        variable Result_v : Accus_t(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Ratio    => tmrVote(Regs(0).Ratio, Regs(1).Ratio, Regs(2).Ratio),
            SftSel   => tmrVote(Regs(0).SftSel, Regs(1).SftSel, Regs(2).SftSel),
            InRdy    => tmrVote(Regs(0).InRdy, Regs(1).InRdy, Regs(2).InRdy),
            InChCnt  => tmrVote(Regs(0).InChCnt, Regs(1).InChCnt, Regs(2).InChCnt),
            FrameCnt => tmrVote(Regs(0).FrameCnt, Regs(1).FrameCnt, Regs(2).FrameCnt),
            VldDiff  => tmrVote(Regs(0).VldDiff, Regs(1).VldDiff, Regs(2).VldDiff),
            DiffVal  => tmrVote(Regs(0).DiffVal, Regs(1).DiffVal, Regs(2).DiffVal),
            VldSum   => tmrVote(Regs(0).VldSum, Regs(1).VldSum, Regs(2).VldSum),
            SumVal   => tmrVote(Regs(0).SumVal, Regs(1).SumVal, Regs(2).SumVal),
            HoldCnt  => tmrVote(Regs(0).HoldCnt, Regs(1).HoldCnt, Regs(2).HoldCnt),
            VldAccu  => tmrVote(Regs(0).VldAccu, Regs(1).VldAccu, Regs(2).VldAccu),
            Accu     => tmrVote(Regs(0).Accu, Regs(1).Accu, Regs(2).Accu)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Component Connection Signals
    signal InBeat      : tmr_sl_t(Tmr_g'range);
    signal InCoef      : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromStringTolerant(GainCorrCoefFmt_g) - 1 downto 0);
    signal CicIn       : tmr_slv_t(Tmr_g'range)(cl_fix_width(CicInFmt_c)-1 downto 0);
    signal CicIn_Valid : tmr_sl_t(Tmr_g'range);
    signal DiffIn_0    : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c)-1 downto 0);

    type DiffTmr_t is array (natural range <>) of Diff_t(0 to Stages_c-1);

    signal DiffDel : DiffTmr_t(Tmr_g'range);

    type SumTapsTmr_t is array (natural range <>) of Diff_t(1 to max(DiffDelay_g-1, 1));

    signal SumTaps : SumTapsTmr_t(Tmr_g'range);

    type AccuStageTmr_t is array (natural range <>) of AccuStage_t(0 to Channels_g-1);

    signal HoldData     : AccuStageTmr_t(Tmr_g'range);
    signal SftIn        : tmr_slv_t(Tmr_g'range)(AccuWidth_c-1 downto 0);
    signal SftOut       : tmr_slv_t(Tmr_g'range)(AccuWidth_c-1 downto 0);
    signal SftOut_Valid : tmr_sl_t(Tmr_g'range);
    signal TdmPar_Valid : tmr_sl_t(Tmr_g'range);
    signal TdmPar_Data  : tmr_slv_t(Tmr_g'range)(AccuWidth_c*Channels_g-1 downto 0);
    signal OutVld       : tmr_slv_t(Tmr_g'range)(0 to Channels_g-1);

    -- Registers that drive an instance
    signal VldSum : tmr_sl_t(Tmr_g'range);
    signal SftSel : tmr_slv_t(Tmr_g'range)(SftSelBits_c - 1 downto 0);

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
        report "osh_fix_cic_intp_tdm_par_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -----------------------------------------------------------------------------------------------
    -- Assertions
    -----------------------------------------------------------------------------------------------
    assert (not GainCorrOn_c) or GainCorrCoefFmt_c.I = 1
        report errorMessage(EntityName_c, "Gain correction coefficient format must have 1 integer bit (or be NONE)")
        severity failure;

    assert (not GainCorrOn_c) or GainCorrCoefFmt_c.S = 0
        report errorMessage(EntityName_c, "Gain correction coefficient format must be unsigned (or be NONE)")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v    : TwoProcess_r;
            variable Ratio_v : std_logic_vector(log2ceil(Ratio_g) - 1 downto 0);
            variable Shift_v : integer;
            variable Sum_v   : std_logic_vector(cl_fix_width(HoldFmt_c)-1 downto 0);
        begin
            -- hold variables stable
            c := r_vote(copy);
            v := c;

            -- Ratio from constant or registered port (register improves timing)
            if FixedRatio_g then
                Ratio_v := toUslv(Ratio_g - 1, Cfg_Ratio(copy)'length);
            else
                Ratio_v := c.Ratio;
            end if;

            -- *** Configuration Registers ***
            if not FixedRatio_g then
                v.Ratio := Cfg_Ratio(copy);
            end if;

            -- Left shift before the integrators (see documentation)
            if not FixedRatio_g then
                -- No range checking (out of range values lead to undefined behavior, see documentation). The modulo only
                -- prevents simulation errors for negative values, in hardware it is a simple truncation.
                Shift_v  := fromUslv(Cfg_Shift(copy));
                v.SftSel := toUslv((MaxShift_c - Shift_v) mod 2**SftSelBits_c, SftSelBits_c);
            end if;

            -- *** Pipe Handling ***
            v.VldDiff(v.VldDiff'low+1 to v.VldDiff'high) := c.VldDiff(c.VldDiff'low to c.VldDiff'high-1);
            v.VldAccu(v.VldAccu'low+1 to v.VldAccu'high) := c.VldAccu(c.VldAccu'low to c.VldAccu'high-1);

            if c.FrameCnt /= 0 then
                v.FrameCnt := c.FrameCnt - 1;
            end if;
            if InBeat(copy) = '1' then
                if c.InChCnt = Channels_g-1 then
                    v.InChCnt  := 0;
                    v.FrameCnt := fromUslv(Ratio_v);
                else
                    v.InChCnt := c.InChCnt + 1;
                end if;
            end if;
            if v.InChCnt = Channels_g-1 and v.FrameCnt /= 0 then
                v.InRdy := '0';
            else
                v.InRdy := '1';
            end if;

            -- *** Stage Diff 1 ***
            -- First differentiator
            v.VldDiff(1) := CicIn_Valid(copy);
            if CicIn_Valid(copy) = '1' then
                v.DiffVal(1) := cl_fix_sub(DiffIn_0(copy), DiffFmt_c,
                                           DiffDel(copy)(0), DiffFmt_c,
                                           DiffFmt_c, Trunc_s, None_s);
            end if;

            -- *** Diff Stages (2 to Order-1) ***
            for stage in 1 to Stages_c-1 loop
                if c.VldDiff(stage) = '1' then
                    v.DiffVal(stage+1) := cl_fix_sub(c.DiffVal(stage), DiffFmt_c,
                                                     DiffDel(copy)(stage), DiffFmt_c,
                                                     DiffFmt_c, Trunc_s, None_s);
                end if;
            end loop;

            -- *** Running Sum ***
            -- Sum over DiffDelay_g samples of the same channel (replaces the last comb stage, see documentation)
            v.VldSum := c.VldDiff(Stages_c);
            if c.VldDiff(Stages_c) = '1' then
                Sum_v := cl_fix_resize(c.DiffVal(Stages_c), DiffFmt_c, HoldFmt_c, Trunc_s, None_s);

                for tap in 1 to DiffDelay_g-1 loop
                    Sum_v := cl_fix_add(Sum_v, HoldFmt_c, SumTaps(copy)(tap), DiffFmt_c, HoldFmt_c, Trunc_s, None_s);
                end loop;

                v.SumVal := Sum_v;
            end if;

            -- *** Sample and Hold ***
            -- Each sample is held for Ratio clock cycles (data is held by osh_fix_sample_hold, valid is generated here)
            v.VldAccu(0) := '0';
            if TdmPar_Valid(copy) = '1' then
                v.VldAccu(0) := '1';
                v.HoldCnt    := fromUslv(Ratio_v);
            elsif c.HoldCnt /= 0 then
                v.VldAccu(0) := '1';
                v.HoldCnt    := c.HoldCnt - 1;
            end if;

            -- *** Stage Accu 1 ***
            -- First accumulator
            if c.VldAccu(0) = '1' then

                for ch in 0 to Channels_g-1 loop
                    v.Accu(1)(ch) := cl_fix_add(c.Accu(1)(ch), AccuFmt_c,
                                                HoldData(copy)(ch), AccuFmt_c,
                                                AccuFmt_c, Trunc_s, None_s);
                end loop;

            end if;

            -- *** Accumulator Stages (2 to Order-1) ***
            for stage in 1 to Stages_c-1 loop
                if c.VldAccu(stage) = '1' then

                    for ch in 0 to Channels_g-1 loop
                        v.Accu(stage+1)(ch) := cl_fix_add(c.Accu(stage+1)(ch), AccuFmt_c,
                                                          c.Accu(stage)(ch), AccuFmt_c,
                                                          AccuFmt_c, Trunc_s, None_s);
                    end loop;

                end if;
            end loop;

            -- Apply to record
            r_next(copy) <= v;

        end process;

        -------------------------------------------------------------------------------------------
        -- Output Assignment
        -------------------------------------------------------------------------------------------
        In_Ready(copy)  <= r_vote(copy).InRdy;
        Out_Valid(copy) <= OutVld(copy)(0);

        -------------------------------------------------------------------------------------------
        -- Simulation Checks
        -------------------------------------------------------------------------------------------
        -- synthesis translate_off
        p_assert : process (Clk) is
            variable ChCnt_v : natural range 0 to Channels_g - 1;
        begin
            if rising_edge(Clk) then
                if Rst(copy) = '1' then
                    ChCnt_v := 0;
                else
                    -- Input TDM frame boundaries
                    if In_Valid(copy) = '1' and r_vote(copy).InRdy = '1' then
                        if In_Last(copy) = '1' then
                            -- Only report if In_Last is asserted when NOT expected
                            assert ChCnt_v = Channels_g - 1
                                report errorMessage(EntityName_c, "In_Last asserted at channel index " &
                                       integer'image(ChCnt_v) & " but expected at " & integer'image(Channels_g - 1))
                                severity error;
                        end if;

                        if ChCnt_v = Channels_g - 1 then
                            ChCnt_v := 0;
                        else
                            ChCnt_v := ChCnt_v + 1;
                        end if;
                    end if;

                    -- Internal consistency (sample and hold must be completed when next sample arrives)
                    assert not (TdmPar_Valid(copy) = '1' and r_vote(copy).HoldCnt /= 0)
                        report errorMessage(EntityName_c, "Internal error: sample arrived during sample and hold")
                        severity error;
                end if;
            end if;
        end process;

        -- synthesis translate_on

        -------------------------------------------------------------------------------------------
        -- Component Instantiations
        -------------------------------------------------------------------------------------------
        -- *** Gain Correction ***
        -- Gain correction is done at the input, so only one multiplier is required for all channels. Rounding errors
        -- are not accumulated because the CIC filter as a whole (combs plus integrators) is an FIR filter.
        InBeat(copy) <= r_vote(copy).InRdy and In_Valid(copy);

        g_coef_fixed : if GainCorrOn_c and FixedRatio_g generate
            InCoef(copy) <= FixedGc_c;
        end generate;

        g_coef_cfg : if not (GainCorrOn_c and FixedRatio_g) generate
            InCoef(copy) <= Cfg_GainCorr(copy);
        end generate;

        -- *** Diff-delays ***
        DiffIn_0(copy) <= cl_fix_resize(CicIn(copy), CicInFmt_c, DiffFmt_c, Trunc_s, None_s);

        -- *** Shifter ***
        -- Integrators are implemented for the maximum ratio. For smaller ratios, the data is shifted left before the
        -- integrators. This is equivalent to shifting the integrator output right (no information is lost) but requires
        -- only one shifter for all channels on the TDM side.
        SftIn(copy) <= cl_fix_resize(r_vote(copy).SumVal, HoldFmt_c, AccuFmt_c, Trunc_s, None_s);

        g_shift_fixed : if FixedRatio_g generate
            SftOut_Valid(copy) <= r_vote(copy).VldSum;
            SftOut(copy)       <= SftIn(copy);
        end generate;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Process
    -----------------------------------------------------------------------------------------------
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).InRdy    <= '0';
                    r(i).InChCnt  <= 0;
                    r(i).FrameCnt <= 0;
                    r(i).VldDiff  <= (others => '0');
                    r(i).VldSum   <= '0';
                    r(i).HoldCnt  <= 0;
                    r(i).VldAccu  <= (others => '0');
                    r(i).Accu     <= (others => (others => (others => '0')));
                end if;
            end if;
        end process;

    end generate;

    i_input : entity work.osh_fix_private_cic_intp_input_core
        generic map (
            InFmt_g     => InFmt_g,
            CoefFmt_g   => GainCorrCoefFmt_g,
            OutFmt_g    => to_string(CicInFmt_c),
            Round_g     => Round_g,
            Saturate_g  => Saturate_g,
            Operation_g => InOperation_c,
            FixedCoef_g => FixedRatio_g,
            Tmr_g       => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Valid  => InBeat,
            In_Data   => In_Data,
            In_Coef   => InCoef,
            Out_Valid => CicIn_Valid,
            Out_Data  => CicIn
        );

    g_diffdel : for stage in 0 to Stages_c-1 generate
        signal DiffDelIn  : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c)-1 downto 0);
        signal DiffDelVld : tmr_sl_t(Tmr_g'range);
        signal DelOut     : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c)-1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            DiffDel(copy)(stage) <= DelOut(copy);
            DiffDelIn(copy)      <= DiffIn_0(copy) when stage = 0 else r_vote(copy).DiffVal(max(stage, 1));
            DiffDelVld(copy)     <= CicIn_Valid(copy) when stage = 0 else r_vote(copy).VldDiff(max(stage, 1));

        end generate;

        i_del : entity work.osh_base_delay_core
            generic map (
                Width_g       => cl_fix_width(DiffFmt_c),
                Delay_g       => Channels_g * DiffDelay_g,
                RstState_g    => true,
                Resource_g    => Resource_g,
                RamBehavior_g => RamBehavior_g,
                RamStyle_g    => RamStyle_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk      => Clk,
                Rst      => Rst,
                In_Data  => DiffDelIn,
                In_Valid => DiffDelVld,
                Out_Data => DelOut
            );

    end generate;

    -- *** Running Sum Taps ***
    -- Tap N holds the sample N samples back (of the same channel)
    g_sumtaps : for tap in 1 to DiffDelay_g-1 generate
        signal TapIn  : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c)-1 downto 0);
        signal TapVld : tmr_sl_t(Tmr_g'range);
        signal DelOut : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c)-1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            TapVld(copy)       <= r_vote(copy).VldDiff(Stages_c);
            SumTaps(copy)(tap) <= DelOut(copy);
            TapIn(copy)        <= r_vote(copy).DiffVal(Stages_c) when tap = 1 else SumTaps(copy)(max(tap-1, 1));

        end generate;

        i_del : entity work.osh_base_delay_core
            generic map (
                Width_g       => cl_fix_width(DiffFmt_c),
                Delay_g       => Channels_g,
                RstState_g    => true,
                Resource_g    => Resource_g,
                RamBehavior_g => RamBehavior_g,
                RamStyle_g    => RamStyle_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk      => Clk,
                Rst      => Rst,
                In_Data  => TapIn,
                In_Valid => TapVld,
                Out_Data => DelOut
            );

    end generate;

    g_shift_conf : if not FixedRatio_g generate

        g_copy : for copy in Tmr_g'range generate

            VldSum(copy) <= r_vote(copy).VldSum;
            SftSel(copy) <= r_vote(copy).SftSel;

        end generate;

        i_sft : entity work.osh_base_dyn_sft_core
            generic map (
                Direction_g       => "LEFT",
                SelBitsPerStage_g => 4,
                MaxShift_g        => max(MaxShift_c, 1),
                Width_g           => AccuWidth_c,
                Tmr_g             => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => VldSum,
                In_Shift  => SftSel,
                In_Data   => SftIn,
                Out_Valid => SftOut_Valid,
                Out_Data  => SftOut
            );

    end generate;

    -- *** TDM to parallel conversion before sample and hold ***
    i_tdmpar : entity work.osh_base_wconv_n2xn_core
        generic map (
            InWidth_g  => AccuWidth_c,
            OutWidth_g => AccuWidth_c * Channels_g,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk         => Clk,
            Rst         => Rst,
            In_Valid    => SftOut_Valid,
            In_Ready    => open,
            In_Data     => SftOut,
            Out_Valid   => TdmPar_Valid,
            Out_Ready   => (others => '1'),
            Out_Data    => TdmPar_Data,
            Out_Last    => open,
            Out_WordEna => open
        );

    -- *** Sample and Hold (per channel) ***
    g_hold : for ch in 0 to Channels_g-1 generate
        signal HoldIn  : tmr_slv_t(Tmr_g'range)(AccuWidth_c-1 downto 0);
        signal HoldOut : tmr_slv_t(Tmr_g'range)(AccuWidth_c-1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            HoldIn(copy)       <= TdmPar_Data(copy)(AccuWidth_c*(ch+1)-1 downto AccuWidth_c*ch);
            HoldData(copy)(ch) <= HoldOut(copy);

        end generate;

        i_hold : entity work.osh_fix_sample_hold_core
            generic map (
                Fmt_g => to_string(AccuFmt_c),
                Tmr_g => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => HoldIn,
                In_Valid  => TdmPar_Valid,
                Out_Data  => HoldOut,
                Out_Valid => open
            );

    end generate;

    -- *** Output Stage (per channel) ***
    g_out : for ch in 0 to Channels_g-1 generate
        signal SftData : tmr_slv_t(Tmr_g'range)(cl_fix_width(SftFmt_c) - 1 downto 0);
        signal SftVld  : tmr_sl_t(Tmr_g'range);
        signal ResVld  : tmr_sl_t(Tmr_g'range);
        signal ResData : tmr_slv_t(Tmr_g'range)(OutWidth_c-1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            SftVld(copy)                                             <= r_vote(copy).VldAccu(Stages_c);
            OutVld(copy)(ch)                                         <= ResVld(copy);
            Out_Data(copy)(OutWidth_c*(ch+1)-1 downto OutWidth_c*ch) <= ResData(copy);

            -- Shift is pure wiring (reinterpretation of the integrator output)
            SftData(copy) <= cl_fix_shift(r_vote(copy).Accu(Stages_c)(ch), AccuFmt_c, -MaxShift_c, SftFmt_c, Trunc_s, None_s);

        end generate;

        i_resize_out : entity work.osh_fix_resize_core
            generic map (
                AFmt_g      => to_string(SftFmt_c),
                ResultFmt_g => to_string(OutFmt_c),
                Round_g     => Round_g,
                Saturate_g  => Saturate_g,
                RoundReg_g  => "auto",
                SatReg_g    => "auto",
                Tmr_g       => Tmr_g
            )
            port map (
                Clk        => Clk,
                Rst        => Rst,
                In_Valid   => SftVld,
                In_A       => SftData,
                Out_Valid  => ResVld,
                Out_Result => ResData
            );

    end generate;

end architecture;
