---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a CIC decimator. It supports one or multiple channels (time-division-multiplexed).
-- The decimation ratio can either be configurable or fixed.
--
-- Documentation: doc/fix/osh_fix_cic_dec_tdm.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_cic_dec_tdm of Open Logic.
-- Wrappers:
--   osh_fix_cic_dec_tdm              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_cic_dec_tdm_dtmr         ports with suffix _0/_1/_2, distributed TMR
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
entity osh_fix_cic_dec_tdm_core is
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
        In_Data      : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Last      : in    tmr_sl_t(Tmr_g'range) := (others => '0');

        -- Output
        Out_Valid    : out   tmr_sl_t(Tmr_g'range);
        Out_Data     : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);
        Out_Last     : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_cic_dec_tdm_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Formats
    constant EntityName_c      : string      := "osh_fix_cic_dec_tdm";
    constant InFmt_c           : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant OutFmt_c          : FixFormat_t := cl_fix_format_from_string(OutFmt_g);
    constant GainCorrCoefFmt_c : FixFormat_t := fixFmtFromStringTolerant(GainCorrCoefFmt_g);

    -- Constants
    constant MaxCicGain_c    : real    := (real(Ratio_g) * real(DiffDelay_g))**real(Order_g);
    constant MaxCicAddBits_c : natural := log2ceil(MaxCicGain_c - 0.1);
    -- ... WORKAROUND: Vivado does real calculations imprecisely. With the -0.1, wrong results are avoided.
    constant MaxShift_c      : natural     := MaxCicAddBits_c;
    constant AccuFmt_c       : FixFormat_t := (InFmt_c.S, InFmt_c.I + MaxCicAddBits_c, InFmt_c.F);
    constant DiffFmt_c       : FixFormat_t := (OutFmt_c.S, InFmt_c.I, OutFmt_c.F + Order_g + 1);
    constant GcInFmt_c       : FixFormat_t := (1, OutFmt_c.I, work.osh_base_pkg_math.min(OutFmt_c.F + 2, DiffFmt_c.F));
    constant SftFmt_c        : FixFormat_t := (AccuFmt_c.S, AccuFmt_c.I, max(AccuFmt_c.F, DiffFmt_c.F));
    constant RealGc_c        : real        := 2.0**real(MaxCicAddBits_c)/MaxCicGain_c;

    constant FixedGc_c : std_logic_vector(cl_fix_width(GainCorrCoefFmt_c) - 1 downto 0) :=
        cl_fix_from_real(RealGc_c, GainCorrCoefFmt_c);

    -- Types
    type Accus_t is array (natural range <>) of std_logic_vector(cl_fix_width(AccuFmt_c) - 1 downto 0);
    type Diff_t is array (natural range <>) of std_logic_vector(cl_fix_width(DiffFmt_c) - 1 downto 0);

    -- Two Process Method
    type TwoProcess_r is record
        -- Accu Section
        Input_0   : std_logic_vector(cl_fix_width(InFmt_c) - 1 downto 0);
        VldAccu   : std_logic_vector(0 to Order_g);
        Accu      : Accus_t(1 to Order_g);
        Rcnt      : integer range 0 to Ratio_g - 1;
        Chcnt     : integer range 0 to Channels_g - 1;
        -- Diff Section
        DiffIn_0  : std_logic_vector(cl_fix_width(DiffFmt_c) - 1 downto 0);
        VldDiff   : std_logic_vector(0 to Order_g);
        DiffVal   : Diff_t(1 to Order_g);
        -- Output
        OutChCnt  : natural range 0 to Channels_g - 1;
        Outp      : std_logic_vector(cl_fix_width(OutFmt_c) - 1 downto 0);
        Out_Valid : std_logic;
        Out_Last  : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Accus_t) return Accus_t is
        variable Result_v : Accus_t(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Diff_t) return Diff_t is
        variable Result_v : Diff_t(a'range);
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
            Input_0   => tmrVote(Regs(0).Input_0, Regs(1).Input_0, Regs(2).Input_0),
            VldAccu   => tmrVote(Regs(0).VldAccu, Regs(1).VldAccu, Regs(2).VldAccu),
            Accu      => tmrVote(Regs(0).Accu, Regs(1).Accu, Regs(2).Accu),
            Rcnt      => tmrVote(Regs(0).Rcnt, Regs(1).Rcnt, Regs(2).Rcnt),
            Chcnt     => tmrVote(Regs(0).Chcnt, Regs(1).Chcnt, Regs(2).Chcnt),
            DiffIn_0  => tmrVote(Regs(0).DiffIn_0, Regs(1).DiffIn_0, Regs(2).DiffIn_0),
            VldDiff   => tmrVote(Regs(0).VldDiff, Regs(1).VldDiff, Regs(2).VldDiff),
            DiffVal   => tmrVote(Regs(0).DiffVal, Regs(1).DiffVal, Regs(2).DiffVal),
            OutChCnt  => tmrVote(Regs(0).OutChCnt, Regs(1).OutChCnt, Regs(2).OutChCnt),
            Outp      => tmrVote(Regs(0).Outp, Regs(1).Outp, Regs(2).Outp),
            Out_Valid => tmrVote(Regs(0).Out_Valid, Regs(1).Out_Valid, Regs(2).Out_Valid),
            Out_Last  => tmrVote(Regs(0).Out_Last, Regs(1).Out_Last, Regs(2).Out_Last)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    type DiffTmr_t is array (natural range <>) of Diff_t(0 to Order_g - 1);

    -- Component Connection Signals
    signal DiffDel : DiffTmr_t(Tmr_g'range);

    type AccusTmr_t is array (natural range <>) of Accus_t(1 to Order_g);

    signal IntDel       : AccusTmr_t(Tmr_g'range);
    signal ShiftVld     : tmr_sl_t(Tmr_g'range);
    signal ShiftDataOut : tmr_slv_t(Tmr_g'range)(cl_fix_width(SftFmt_c) - 1 downto 0);

    -- Gain Correction Signals
    signal CompOut    : tmr_slv_t(Tmr_g'range)(cl_fix_width(OutFmt_c) - 1 downto 0);
    signal CompOutVld : tmr_sl_t(Tmr_g'range);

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
        report "osh_fix_cic_dec_tdm_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
    assert (compareNoCase(GainCorrCoefFmt_g, "NONE") or GainCorrCoefFmt_c.I = 1)
        report errorMessage(EntityName_c, "Gain correction coefficient format must have 1 integer bit (or be NONE)")
        severity failure;

    assert (compareNoCase(GainCorrCoefFmt_g, "NONE") or GainCorrCoefFmt_c.S = 0)
        report errorMessage(EntityName_c, "Gain correction coefficient format must be unsigned (or be NONE)")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v     : TwoProcess_r;
            variable AccuIn_v : Accus_t(1 to Order_g);
            variable Ratio_v  : std_logic_vector(log2ceil(Ratio_g) - 1 downto 0);
        begin
            -- hold variables stable
            c := r_vote(copy);
            v := c;

            -- Ratio from port or constant
            if FixedRatio_g then
                Ratio_v := toUslv(Ratio_g - 1, Cfg_Ratio(copy)'length);
            else
                Ratio_v := Cfg_Ratio(copy);
            end if;

            -- *** Pipe Handling ***
            v.VldAccu(v.VldAccu'low + 1 to v.VldAccu'high) := c.VldAccu(c.VldAccu'low to c.VldAccu'high - 1);
            v.VldDiff(v.VldDiff'low + 1 to v.VldDiff'high) := c.VldDiff(c.VldDiff'low to c.VldDiff'high - 1);

            -- *** Stage Accu 0 ***
            -- Input Registers
            v.VldAccu(0) := In_Valid(copy);
            v.Input_0    := In_Data(copy);

            -- Select accumulator input (register for single channel, delay line other wise)
            if Channels_g = 1 then
                AccuIn_v := c.Accu;
            else
                AccuIn_v := IntDel(copy);
            end if;

            -- *** Stage Accu 1 ***
            -- First accumulator
            if c.VldAccu(0) = '1' then
                v.Accu(1) := cl_fix_add(AccuIn_v(1), AccuFmt_c,
                                        c.Input_0, InFmt_c,
                                        AccuFmt_c, Trunc_s, None_s);
            end if;

            -- *** Accumuator Stages (2 to Order) ***
            for stage in 1 to Order_g - 1 loop
                if c.VldAccu(stage) = '1' then
                    v.Accu(stage + 1) := cl_fix_add(AccuIn_v(stage + 1), AccuFmt_c,
                                                    c.Accu(stage), AccuFmt_c,
                                                    AccuFmt_c, Trunc_s, None_s);
                end if;
            end loop;

            -- *** Stage Diff 0 ***
            -- Decimate
            v.VldDiff(0) := '0';
            if ShiftVld(copy) = '1' then
                -- channel counter
                if c.Chcnt = 0 then
                    v.Chcnt := Channels_g - 1;
                    if c.Rcnt = 0 then
                        v.Rcnt := fromUslv(Ratio_v);
                    else
                        v.Rcnt := c.Rcnt - 1;
                    end if;
                else
                    v.Chcnt := c.Chcnt - 1;
                end if;
                -- Resample
                if c.Rcnt = 0 then
                    v.VldDiff(0) := '1';
                    v.DiffIn_0   := cl_fix_resize(ShiftDataOut(copy), SftFmt_c, DiffFmt_c, Trunc_s, None_s);
                end if;
            end if;

            -- *** Stage Diff 1 ***
            -- First differentiator
            if c.VldDiff(0) = '1' then
                -- Differentiate
                v.DiffVal(1) := cl_fix_sub(c.DiffIn_0, DiffFmt_c,
                                           DiffDel(copy)(0), DiffFmt_c,
                                           DiffFmt_c, Trunc_s, None_s);
            end if;

            -- *** Diff Stages ***
            -- Differentiators
            for stage in 1 to Order_g - 1 loop
                if c.VldDiff(stage) = '1' then
                    -- Differentiate
                    v.DiffVal(stage + 1) := cl_fix_sub(c.DiffVal(stage), DiffFmt_c,
                                                       DiffDel(copy)(stage), DiffFmt_c,
                                                       DiffFmt_c, Trunc_s, None_s);
                end if;
            end loop;

            -- *** Output Assignment ***
            v.Outp      := CompOut(copy);
            v.Out_Valid := CompOutVld(copy);

            -- *** Last calculation for TDM output ***
            v.Out_Last := '0';
            if v.Out_Valid = '1' then
                if c.OutChCnt = Channels_g - 1 then
                    v.Out_Last := '1';
                    v.OutChCnt := 0;
                else
                    v.OutChCnt := c.OutChCnt + 1;
                end if;
            end if;

            -- Apply to record
            r_next(copy) <= v;

        end process;

        -------------------------------------------------------------------------------------------
        -- Output Assignment
        -------------------------------------------------------------------------------------------
        Out_Valid(copy) <= r_vote(copy).Out_Valid;
        Out_Data(copy)  <= r_vote(copy).Outp;
        Out_Last(copy)  <= r_vote(copy).Out_Last;

        -------------------------------------------------------------------------------------------
        -- Input TDM Validation
        -------------------------------------------------------------------------------------------
        -- synthesis translate_off
        p_assert_in : process (Clk) is
            variable ChCnt_v : natural range 0 to Channels_g - 1;
        begin
            if rising_edge(Clk) then
                if Rst(copy) = '1' then
                    ChCnt_v := 0;
                elsif In_Valid(copy) = '1' then
                    if In_Last(copy) = '1' then
                        -- Only report if In_Last is asserted when NOT expected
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

        -- synthesis translate_on

        g_shift_fixed : if FixedRatio_g generate
            -- Shift is combinatorial because it is pure wiring
            ShiftVld(copy)     <= r_vote(copy).VldAccu(Order_g);
            ShiftDataOut(copy) <= cl_fix_shift(r_vote(copy).Accu(Order_g), AccuFmt_c, -MaxShift_c, SftFmt_c, Trunc_s, None_s);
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
                    r(i).VldAccu   <= (others => '0');
                    r(i).Accu      <= (others => (others => '0'));
                    r(i).Rcnt      <= 0;
                    r(i).Chcnt     <= Channels_g - 1;
                    r(i).VldDiff   <= (others => '0');
                    r(i).OutChCnt  <= 0;
                    r(i).Out_Valid <= '0';
                    r(i).Out_Last  <= '0';
                end if;
            end if;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Component Instantiations
    -----------------------------------------------------------------------------------------------
    -- *** Gain Correction Chain ***
    g_gc : if not compareNoCase(GainCorrCoefFmt_g, "NONE") generate
        signal GcIn_Data  : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c) - 1 downto 0);
        signal GcIn_Valid : tmr_sl_t(Tmr_g'range);
        signal GcIn_Coef  : tmr_slv_t(Tmr_g'range)(cl_fix_width(GainCorrCoefFmt_c) - 1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            GcIn_Data(copy)  <= r_vote(copy).DiffVal(Order_g);
            GcIn_Valid(copy) <= r_vote(copy).VldDiff(Order_g);
            GcIn_Coef(copy)  <= FixedGc_c when FixedRatio_g else Cfg_GainCorr(copy);

        end generate;

        i_gain : entity work.osh_fix_private_cic_gain_core
            generic map (
                InFmt_g     => to_string(DiffFmt_c),
                GcInFmt_g   => to_string(GcInFmt_c),
                CoefFmt_g   => to_string(GainCorrCoefFmt_c),
                OutFmt_g    => to_string(OutFmt_c),
                Round_g     => Round_g,
                Saturate_g  => Saturate_g,
                FixedCoef_g => FixedRatio_g,
                Tmr_g       => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => GcIn_Valid,
                In_Data   => GcIn_Data,
                In_Coef   => GcIn_Coef,
                Out_Valid => CompOutVld,
                Out_Data  => CompOut
            );

    end generate;

    g_no_gc : if compareNoCase(GainCorrCoefFmt_g, "NONE") generate
        signal ResIn_Data  : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c) - 1 downto 0);
        signal ResIn_Valid : tmr_sl_t(Tmr_g'range);
    begin

        g_copy : for copy in Tmr_g'range generate

            ResIn_Data(copy)  <= r_vote(copy).DiffVal(Order_g);
            ResIn_Valid(copy) <= r_vote(copy).VldDiff(Order_g);

        end generate;

        i_resize_out : entity work.osh_fix_resize_core
            generic map (
                AFmt_g      => to_string(DiffFmt_c),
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
                In_Valid   => ResIn_Valid,
                In_A       => ResIn_Data,
                Out_Valid  => CompOutVld,
                Out_Result => CompOut
            );

    end generate;

    -- *** Dynamic Shifter ***
    -- For configurable ratio, the shift is dynamic. For fixed ratio it is fixed.
    g_shift_conf : if not FixedRatio_g generate
        signal ShiftSel    : tmr_slv_t(Tmr_g'range)(log2ceil(MaxShift_c + 1) - 1 downto 0);
        signal ShiftDataIn : tmr_slv_t(Tmr_g'range)(cl_fix_width(SftFmt_c) - 1 downto 0);
        signal ShiftInVld  : tmr_sl_t(Tmr_g'range);
    begin

        g_copy : for copy in Tmr_g'range generate

            ShiftInVld(copy) <= r_vote(copy).VldAccu(Order_g);

            ShiftSel(copy)    <= Cfg_Shift(copy)(log2ceil(MaxShift_c + 1) - 1 downto 0);
            ShiftDataIn(copy) <= cl_fix_resize(r_vote(copy).Accu(Order_g), AccuFmt_c, SftFmt_c);

        end generate;

        i_sft : entity work.osh_base_dyn_sft_core
            generic map (
                Direction_g       => "RIGHT",
                SelBitsPerStage_g => 4,
                MaxShift_g        => MaxShift_c,
                Width_g           => cl_fix_width(SftFmt_c),
                SignExtend_g      => true,
                Tmr_g             => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => ShiftInVld,
                In_Shift  => ShiftSel,
                In_Data   => ShiftDataIn,
                Out_Valid => ShiftVld,
                Out_Data  => ShiftDataOut
            );

    end generate;

    -- *** Diff-delays ***
    g_diffdel : for stage in 0 to Order_g - 1 generate
        signal DiffDelIn : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c) - 1 downto 0);
        signal DiffVldIn : tmr_sl_t(Tmr_g'range);
        signal DelOut    : tmr_slv_t(Tmr_g'range)(cl_fix_width(DiffFmt_c)-1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            DiffDel(copy)(stage) <= DelOut(copy);
            DiffDelIn(copy)      <= r_vote(copy).DiffIn_0 when stage = 0 else r_vote(copy).DiffVal(max(stage, 1));
            DiffVldIn(copy)      <= r_vote(copy).VldDiff(0) when stage = 0 else r_vote(copy).VldDiff(max(stage, 1));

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
                -- Data
                In_Data  => DiffDelIn,
                In_Valid => DiffVldIn,
                Out_Data => DelOut
            );

    end generate;

    -- *** Int-delays ***
    g_intdel_yes : if Channels_g > 1 generate

        g_intdel : for stage in 0 to Order_g - 1 generate
            signal DelIn  : tmr_slv_t(Tmr_g'range)(cl_fix_width(AccuFmt_c)-1 downto 0);
            signal DelVld : tmr_sl_t(Tmr_g'range);
            signal DelOut : tmr_slv_t(Tmr_g'range)(cl_fix_width(AccuFmt_c)-1 downto 0);
        begin

            g_copy : for copy in Tmr_g'range generate

                DelIn(copy)             <= r_vote(copy).Accu(stage + 1);
                DelVld(copy)            <= r_vote(copy).VldAccu(stage);
                IntDel(copy)(stage + 1) <= DelOut(copy);

            end generate;

            i_del : entity work.osh_base_delay_core
                generic map (
                    Width_g       => cl_fix_width(AccuFmt_c),
                    Delay_g       => Channels_g - 1,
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
                    -- Data
                    In_Data  => DelIn,
                    In_Valid => DelVld,
                    Out_Data => DelOut
                );

        end generate;

    end generate;

end architecture;
