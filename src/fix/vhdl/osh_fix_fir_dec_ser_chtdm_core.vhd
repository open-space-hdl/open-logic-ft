---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a decimating FIR filter. It supports multiple channels (time-division-
-- multiplexed). All channels share the same coefficient set. The filter taps are computed serially
-- (one tap per clock cycle) using a single multiplier.
--
-- Documentation: doc/fix/osh_fix_fir_dec_ser_chtdm.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_fir_dec_ser_chtdm of Open Logic.
-- Wrappers:
--   osh_fix_fir_dec_ser_chtdm        plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_fir_dec_ser_chtdm_dtmr   ports with suffix _0/_1/_2, distributed TMR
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
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_string.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_fir_dec_ser_chtdm_core is
    generic (
        -- Formats
        InFmt_g           : string;
        OutFmt_g          : string;
        CoefFmt_g         : string;
        Channels_g        : positive;
        MaxRatio_g        : positive;
        MaxTaps_g         : positive;
        RuntimeCfg_g      : boolean    := false;
        GuardBits_g       : natural    := 1;
        Round_g           : string     := FixRound_Trunc_c;
        Saturate_g        : string     := FixSaturate_Warn_c;
        MultRegs_g        : positive   := 1;
        CoefInit_g        : string     := "0.0";
        CoefStorageType_g : string     := "ROM";
        CoefRamReadback_g : boolean    := false;
        CoefRamBehavior_g : string     := "RBW";
        CoefMemStyle_g    : string     := "auto";
        DataRamBehavior_g : string     := "RBW";
        DataMemStyle_g    : string     := "auto";
        Tmr_g             : tmr_mode_t := TmrNone_c;
        RamTmr_g          : boolean    := true  -- Only used for TmrDistributed_c
    -- Filter parameters
    -- Arithmetic
    -- Coefficient storage
    -- Data RAM
    );
    port (
        -- Control Ports
        Clk          : in    std_logic;
        Rst          : in    tmr_sl_t(Tmr_g'range);
        -- Runtime Config (only change during Rst = '1')
        Cfg_Ratio    : in    tmr_slv_t(Tmr_g'range)(log2Ceil(MaxRatio_g) - 1 downto 0)             := (others => toUslv(MaxRatio_g - 1, log2Ceil(MaxRatio_g)));
        Cfg_Taps     : in    tmr_slv_t(Tmr_g'range)(log2Ceil(MaxTaps_g) - 1 downto 0)              := (others => toUslv(MaxTaps_g - 1, log2Ceil(MaxTaps_g)));
        -- Coefficient Config Port
        Coef_Addr    : in    tmr_slv_t(Tmr_g'range)(log2Ceil(MaxTaps_g) - 1 downto 0)              := (others => (others => '0'));
        Coef_WrEna   : in    tmr_sl_t(Tmr_g'range)                                                 := (others => '0');
        Coef_WrData  : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0) := (others => (others => '0'));
        Coef_RdEna   : in    tmr_sl_t(Tmr_g'range)                                                 := (others => '0');
        Coef_RdData  : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);
        Coef_RdValid : out   tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid     : in    tmr_sl_t(Tmr_g'range);
        In_Data      : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Last      : in    tmr_sl_t(Tmr_g'range)                                                 := (others => '0');
        -- Output
        Out_Valid    : out   tmr_sl_t(Tmr_g'range);
        Out_Data     : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);
        Out_Last     : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_fir_dec_ser_chtdm_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Entity Name ***
    constant EntityName_c : string := "osh_fix_fir_dec_ser_chtdm";

    -- *** Formats ***
    constant InFmt_c   : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant OutFmt_c  : FixFormat_t := cl_fix_format_from_string(OutFmt_g);
    constant CoefFmt_c : FixFormat_t := cl_fix_format_from_string(CoefFmt_g);
    constant MultFmt_c : FixFormat_t := cl_fix_mult_fmt(InFmt_c, CoefFmt_c);
    constant AccuFmt_c : FixFormat_t := (1, OutFmt_c.I + GuardBits_g, MultFmt_c.F);

    -- *** Pipeline Stage Constant ***
    constant AccuStage_c : natural := 4 + MultRegs_g;

    -- *** Memory Sizing ***
    constant DataMemDepthReq_c : natural := MaxTaps_g + MaxRatio_g;
    constant DataMemAddrBits_c : natural := log2Ceil(DataMemDepthReq_c);
    constant DataMemDepth_c    : natural := 2 ** DataMemAddrBits_c;
    constant CoefMemDepth_c    : natural := 2 ** log2Ceil(MaxTaps_g);

    -- *** Types ***
    subtype InData_t   is std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
    subtype OutData_t  is std_logic_vector(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);

    type InData_a  is array (natural range <>) of InData_t;
    type ChNr_a    is array (natural range <>) of std_logic_vector(log2Ceil(Channels_g) - 1 downto 0);

    -- *** Two Process Record ***
    type TwoProcess_r is record
        -- Stage 0
        Vld           : std_logic_vector(0 to 1);
        InSig         : InData_a(0 to 1);
        ChannelNr     : ChNr_a(0 to 3);
        FirstAfterRst : std_logic;
        -- Stage 1 state
        TapWrAddr     : std_logic_vector(DataMemAddrBits_c - 1 downto 0);
        Tap0Addr      : std_logic_vector(DataMemAddrBits_c - 1 downto 0);
        DecCnt        : std_logic_vector(log2Ceil(MaxRatio_g) - 1 downto 0);
        TapCnt        : std_logic_vector(log2Ceil(MaxTaps_g) - 1 downto 0);
        CalcChnl_1    : std_logic_vector(log2Ceil(Channels_g) - 1 downto 0);
        CalcChnl_2    : std_logic_vector(log2Ceil(Channels_g) - 1 downto 0);
        CalcChnl_3    : std_logic_vector(log2Ceil(Channels_g) - 1 downto 0);
        TapRdAddr_2   : std_logic_vector(DataMemAddrBits_c - 1 downto 0);
        CoefRdAddr_2  : std_logic_vector(log2Ceil(MaxTaps_g) - 1 downto 0);
        -- Pipeline control
        CalcOn        : std_logic_vector(1 to AccuStage_c);
        Last          : std_logic_vector(1 to AccuStage_c);
        First         : std_logic_vector(1 to AccuStage_c);
        -- Stage 3 / 4 state
        FirstTapLoop  : std_logic;
        TapRdAddr_3   : std_logic_vector(DataMemAddrBits_c - 1 downto 0);
        ReplaceZero   : std_logic;
        -- Output channel counter
        OutChCnt      : natural range 0 to Channels_g - 1;
        Out_Valid     : std_logic;
        Out_Last      : std_logic;
        Out_Data      : OutData_t;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : InData_a) return InData_a is
        variable Result_v : InData_a(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : ChNr_a) return ChNr_a is
        variable Result_v : ChNr_a(a'range);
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
            Vld           => tmrVote(Regs(0).Vld, Regs(1).Vld, Regs(2).Vld),
            InSig         => tmrVote(Regs(0).InSig, Regs(1).InSig, Regs(2).InSig),
            ChannelNr     => tmrVote(Regs(0).ChannelNr, Regs(1).ChannelNr, Regs(2).ChannelNr),
            FirstAfterRst => tmrVote(Regs(0).FirstAfterRst, Regs(1).FirstAfterRst, Regs(2).FirstAfterRst),
            TapWrAddr     => tmrVote(Regs(0).TapWrAddr, Regs(1).TapWrAddr, Regs(2).TapWrAddr),
            Tap0Addr      => tmrVote(Regs(0).Tap0Addr, Regs(1).Tap0Addr, Regs(2).Tap0Addr),
            DecCnt        => tmrVote(Regs(0).DecCnt, Regs(1).DecCnt, Regs(2).DecCnt),
            TapCnt        => tmrVote(Regs(0).TapCnt, Regs(1).TapCnt, Regs(2).TapCnt),
            CalcChnl_1    => tmrVote(Regs(0).CalcChnl_1, Regs(1).CalcChnl_1, Regs(2).CalcChnl_1),
            CalcChnl_2    => tmrVote(Regs(0).CalcChnl_2, Regs(1).CalcChnl_2, Regs(2).CalcChnl_2),
            CalcChnl_3    => tmrVote(Regs(0).CalcChnl_3, Regs(1).CalcChnl_3, Regs(2).CalcChnl_3),
            TapRdAddr_2   => tmrVote(Regs(0).TapRdAddr_2, Regs(1).TapRdAddr_2, Regs(2).TapRdAddr_2),
            CoefRdAddr_2  => tmrVote(Regs(0).CoefRdAddr_2, Regs(1).CoefRdAddr_2, Regs(2).CoefRdAddr_2),
            CalcOn        => tmrVote(Regs(0).CalcOn, Regs(1).CalcOn, Regs(2).CalcOn),
            Last          => tmrVote(Regs(0).Last, Regs(1).Last, Regs(2).Last),
            First         => tmrVote(Regs(0).First, Regs(1).First, Regs(2).First),
            FirstTapLoop  => tmrVote(Regs(0).FirstTapLoop, Regs(1).FirstTapLoop, Regs(2).FirstTapLoop),
            TapRdAddr_3   => tmrVote(Regs(0).TapRdAddr_3, Regs(1).TapRdAddr_3, Regs(2).TapRdAddr_3),
            ReplaceZero   => tmrVote(Regs(0).ReplaceZero, Regs(1).ReplaceZero, Regs(2).ReplaceZero),
            OutChCnt      => tmrVote(Regs(0).OutChCnt, Regs(1).OutChCnt, Regs(2).OutChCnt),
            Out_Valid     => tmrVote(Regs(0).Out_Valid, Regs(1).Out_Valid, Regs(2).Out_Valid),
            Out_Last      => tmrVote(Regs(0).Out_Last, Regs(1).Out_Last, Regs(2).Out_Last),
            Out_Data      => tmrVote(Regs(0).Out_Data, Regs(1).Out_Data, Regs(2).Out_Data)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Component Connection Signals ***
    signal DataRamWrEna  : tmr_sl_t(Tmr_g'range);
    signal DataRamWrData : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
    signal DataRamWrAddr : tmr_slv_t(Tmr_g'range)(DataMemAddrBits_c + log2Ceil(Channels_g) - 1 downto 0);
    signal DataRamRdAddr : tmr_slv_t(Tmr_g'range)(DataMemAddrBits_c + log2Ceil(Channels_g) - 1 downto 0);
    signal DataRamDout_3 : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
    signal CoefRamDout_3 : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);
    signal ResizeData    : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);
    signal ResizeValid   : tmr_sl_t(Tmr_g'range);
    signal TapIn         : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
    signal AccuFirst     : tmr_sl_t(Tmr_g'range);
    signal AccuLast      : tmr_sl_t(Tmr_g'range);

    -- *** Runtime Config Signals ***
    signal Cfg_Taps_I  : tmr_slv_t(Tmr_g'range)(log2Ceil(MaxTaps_g) - 1 downto 0);
    signal Cfg_Ratio_I : tmr_slv_t(Tmr_g'range)(log2Ceil(MaxRatio_g) - 1 downto 0);

    -- Registers that drive an instance
    signal CoefRdAddr_2 : tmr_slv_t(Tmr_g'range)(log2Ceil(MaxTaps_g) - 1 downto 0);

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
        report "osh_fix_fir_dec_ser_chtdm_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- Runtime configurability
        Cfg_Taps_I(copy)  <= Cfg_Taps(copy) when RuntimeCfg_g else toUslv(MaxTaps_g - 1, Cfg_Taps_I(copy)'length);
        Cfg_Ratio_I(copy) <= Cfg_Ratio(copy) when RuntimeCfg_g else toUslv(MaxRatio_g - 1, Cfg_Ratio_I(copy)'length);

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            -- *** Pipe Handling ***
            v.Vld(1)                   := c.Vld(0);
            v.InSig(1)                 := c.InSig(0);
            v.ChannelNr(1 to 3)        := c.ChannelNr(0 to 2);
            v.CalcOn(2 to AccuStage_c) := c.CalcOn(1 to AccuStage_c - 1);
            v.Last(2 to AccuStage_c)   := c.Last(1 to AccuStage_c - 1);
            v.First(2 to AccuStage_c)  := c.First(1 to AccuStage_c - 1);

            -- *** Stage 0: Input Register ***
            v.Vld(0)   := In_Valid(copy);
            v.InSig(0) := In_Data(copy);

            if In_Valid(copy) = '1' then
                if unsigned(c.ChannelNr(0)) = Channels_g - 1 or c.FirstAfterRst = '1' then
                    v.ChannelNr(0)  := (others => '0');
                    v.FirstAfterRst := '0';
                else
                    v.ChannelNr(0) := std_logic_vector(unsigned(c.ChannelNr(0)) + 1);
                end if;
            end if;

            -- *** Stage 1: Data RAM Write, Decimation & Calculation Control ***
            -- Advance tap write address when last channel's sample arrives
            if (c.Vld(1) = '1') and (unsigned(c.ChannelNr(1)) = Channels_g - 1) then
                v.TapWrAddr := std_logic_vector(unsigned(c.TapWrAddr) + 1);
            end if;

            -- Tap count decrement
            v.First(1) := '0';
            v.Last(1)  := '0';
            v.TapCnt   := std_logic_vector(unsigned(c.TapCnt) - 1);

            -- Last tap of a channel
            if unsigned(c.TapCnt) = 1 or unsigned(Cfg_Taps_I(copy)) = 0 then
                v.Last(1) := '1';
            end if;

            -- Move to next channel or finish calculation
            if unsigned(c.TapCnt) = 0 then
                if unsigned(c.CalcChnl_1) = Channels_g - 1 then
                    v.CalcOn(1) := '0';
                else
                    v.First(1)   := '1';
                    v.CalcChnl_1 := std_logic_vector(unsigned(c.CalcChnl_1) + 1);
                    v.TapCnt     := Cfg_Taps_I(copy);
                end if;
            end if;

            -- Start new calculation when all channels' input samples have arrived
            if c.Vld(0) = '1' then
                if unsigned(c.ChannelNr(0)) = Channels_g - 1 then
                    if unsigned(c.DecCnt) = 0 then
                        v.Tap0Addr   := c.TapWrAddr;
                        v.TapCnt     := Cfg_Taps_I(copy);
                        v.CalcOn(1)  := '1';
                        v.First(1)   := '1';
                        v.CalcChnl_1 := (others => '0');
                        v.DecCnt     := Cfg_Ratio_I(copy);
                        -- The idle TapCnt countdown may have set Last(1) spuriously because it is freerunning. We clear
                        -- it in case it would be on by incident.
                        v.Last(1) := '0';
                    else
                        v.DecCnt := std_logic_vector(unsigned(c.DecCnt) - 1);
                    end if;
                end if;
            end if;

            -- *** Stage 2: Address Calculation ***
            v.CalcChnl_2   := c.CalcChnl_1;
            v.TapRdAddr_2  := std_logic_vector(unsigned(c.Tap0Addr) - unsigned(c.TapCnt));
            v.CoefRdAddr_2 := c.TapCnt;

            -- *** Stage 3: Pipeline TapRdAddr and CalcChnl (RAM data arrives next cycle) ***
            v.TapRdAddr_3 := c.TapRdAddr_2;
            v.CalcChnl_3  := c.CalcChnl_2;

            -- Track when zero-replacement can be disabled
            -- CalcChnl_3 is used (not ChannelNr) so the check works regardless of input stalls
            if c.FirstTapLoop = '0' then
                v.ReplaceZero := '0';
            elsif c.CalcOn(3) = '1' then
                if c.First(3) = '1' and unsigned(c.TapRdAddr_3) <= unsigned(Cfg_Ratio_I(copy)) then
                    v.ReplaceZero := '0';
                    if unsigned(c.CalcChnl_3) = Channels_g - 1 then
                        v.FirstTapLoop := '0';
                    end if;
                elsif c.Last(3) = '1' then
                    v.ReplaceZero := '1';
                elsif unsigned(c.TapRdAddr_3) = 0 then
                    v.ReplaceZero := '0';
                end if;
            end if;

            -- *** Output: capture result from osh_fix_resize ***
            v.Out_Valid := '0';
            v.Out_Last  := '0';
            if ResizeValid(copy) = '1' then
                v.Out_Valid := '1';
                v.Out_Data  := ResizeData(copy);
                if c.OutChCnt = Channels_g - 1 then
                    v.Out_Last := '1';
                    v.OutChCnt := 0;
                else
                    v.OutChCnt := c.OutChCnt + 1;
                end if;
            end if;

            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Output Assignment
        -------------------------------------------------------------------------------------------
        Out_Valid(copy) <= r_vote(copy).Out_Valid;
        Out_Data(copy)  <= r_vote(copy).Out_Data;
        Out_Last(copy)  <= r_vote(copy).Out_Last;

        -------------------------------------------------------------------------------------------
        -- Multiplier Input MUX and Accumulator Control
        -------------------------------------------------------------------------------------------
        -- Replace unwritten RAM locations with zeros for bit-trueness at startup
        p_tap_in : process (all) is
        begin
            if r_vote(copy).ReplaceZero = '0' or unsigned(r_vote(copy).TapRdAddr_3) <= unsigned(Cfg_Ratio_I(copy)) then
                TapIn(copy) <= DataRamDout_3(copy);
            else
                TapIn(copy) <= (others => '0');
            end if;
        end process;

        AccuFirst(copy) <= r_vote(copy).First(AccuStage_c);
        AccuLast(copy)  <= r_vote(copy).Last(AccuStage_c) and r_vote(copy).CalcOn(AccuStage_c);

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

                    -- Check Tap Count > 1
                    assert unsigned(Cfg_Taps(copy)) >= 1 or RuntimeCfg_g = false
                        report errorMessage(EntityName_c, "Cfg_Taps must be >= 0 (1 tap filter is not supported)")
                        severity error;

                    -- Check TDM Timing
                    if In_Last(copy) = '1' then
                        assert ChCnt_v = Channels_g - 1
                            report errorMessage(EntityName_c, "In_Last asserted at channel index " &
                                   integer'image(ChCnt_v) & " but expected at " &
                                   integer'image(Channels_g - 1))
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

        CoefRdAddr_2(copy) <= r_vote(copy).CoefRdAddr_2;

        -- *** Data RAM (Simple Dual Port: one write port, one read port) ***
        DataRamWrEna(copy)  <= r_vote(copy).Vld(1);
        DataRamWrData(copy) <= r_vote(copy).InSig(1);
        DataRamWrAddr(copy) <= r_vote(copy).ChannelNr(1) & r_vote(copy).TapWrAddr;
        DataRamRdAddr(copy) <= r_vote(copy).CalcChnl_2 & r_vote(copy).TapRdAddr_2;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Assertions
    -----------------------------------------------------------------------------------------------
    -- synthesis translate_off
    assert Channels_g >= 2
        report errorMessage(EntityName_c, "Channels_g must be >= 2. For single-channel use a non-TDM variant.")
        severity error;
    -- synthesis translate_on

    -- synthesis translate_off
    assert MaxRatio_g >= 2
        report errorMessage(EntityName_c, "MaxRatio_g must be >= 2.")
        severity error;
    -- synthesis translate_on

    -- synthesis translate_off
    assert MaxTaps_g >= 2
        report errorMessage(EntityName_c, "MaxTaps_g must be >= 2.")
        severity error;
    -- synthesis translate_on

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
                    r(i).FirstAfterRst <= '1';
                    r(i).Vld           <= (others => '0');
                    r(i).ChannelNr(0)  <= (others => '0');
                    r(i).CalcChnl_1    <= (others => '0');
                    r(i).TapWrAddr     <= (others => '0');
                    r(i).DecCnt        <= (others => '0');
                    r(i).CalcOn        <= (others => '0');
                    r(i).Last          <= (others => '0');
                    r(i).First         <= (others => '0');
                    r(i).Out_Valid     <= '0';
                    r(i).Out_Last      <= '0';
                    r(i).ReplaceZero   <= '1';
                    r(i).FirstTapLoop  <= '1';
                    r(i).OutChCnt      <= 0;
                    r(i).TapCnt        <= Cfg_Taps_I(Src_c);
                end if;
            end if;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Component Instantiations
    -----------------------------------------------------------------------------------------------
    -- *** Multiplier, Accumulator and Output Resize ***
    i_macc : entity work.osh_fix_private_fir_ser_core
        generic map (
            InFmt_g    => InFmt_g,
            CoefFmt_g  => CoefFmt_g,
            AccuFmt_g  => to_string(AccuFmt_c),
            OutFmt_g   => OutFmt_g,
            Round_g    => Round_g,
            Saturate_g => Saturate_g,
            MultRegs_g => MultRegs_g,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk        => Clk,
            Rst        => Rst,
            In_Tap     => TapIn,
            In_Coef    => CoefRamDout_3,
            Accu_First => AccuFirst,
            Accu_Last  => AccuLast,
            Out_Valid  => ResizeValid,
            Out_Data   => ResizeData
        );

    -- *** Coefficient Storage ***
    i_coef : entity work.osh_fix_coef_storage_core
        generic map (
            Depth_g       => CoefMemDepth_c,
            Fmt_g         => CoefFmt_g,
            Init_g        => CoefInit_g,
            StorageType_g => CoefStorageType_g,
            RamReadback_g => CoefRamReadback_g,
            RamBehavior_g => CoefRamBehavior_g,
            RdLatency_g   => 1,
            MemStyle_g    => CoefMemStyle_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk          => Clk,
            Rst          => Rst,
            Cfg_Addr     => Coef_Addr,
            Cfg_WrEna    => Coef_WrEna,
            Cfg_WrData   => Coef_WrData,
            Cfg_RdEna    => Coef_RdEna,
            Cfg_RdData   => Coef_RdData,
            Cfg_RdValid  => Coef_RdValid,
            Coef_Addr    => CoefRdAddr_2,
            Coef_RdEna   => (others => '1'),
            Coef_RdData  => CoefRamDout_3,
            Coef_RdValid => open
        );

    i_data_ram : entity work.osh_base_ram_sdp_core
        generic map (
            Depth_g       => DataMemDepth_c * Channels_g,
            Width_g       => fixFmtWidthFromString(InFmt_g),
            RdLatency_g   => 1,
            RamStyle_g    => DataMemStyle_g,
            RamBehavior_g => DataRamBehavior_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk     => Clk,
            Rst     => Rst,
            Wr_Addr => DataRamWrAddr,
            Wr_Ena  => DataRamWrEna,
            Wr_Data => DataRamWrData,
            Rd_Addr => DataRamRdAddr,
            Rd_Ena  => (others => '1'),
            Rd_Data => DataRamDout_3
        );

end architecture;
