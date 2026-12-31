---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a decimating FIR filter. It supports multiple channels that are processed
-- in parallel (all channel samples arrive in the same clock cycle, concatenated into one wide
-- vector). All channels share the same coefficient set. The filter taps are computed serially
-- (one tap per clock cycle) using one multiplier per channel.
--
-- Documentation: doc/fix/osh_fix_fir_dec_ser_chpar.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_fir_dec_ser_chpar of Open Logic.
-- Wrappers:
--   osh_fix_fir_dec_ser_chpar        plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_fir_dec_ser_chpar_dtmr   ports with suffix _0/_1/_2, distributed TMR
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
entity osh_fix_fir_dec_ser_chpar_core is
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
        -- Input (all channels concatenated, channel 0 in the LSBs)
        In_Valid     : in    tmr_sl_t(Tmr_g'range);
        In_Data      : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) * Channels_g - 1 downto 0);
        -- Output (all channels concatenated, channel 0 in the LSBs)
        Out_Valid    : out   tmr_sl_t(Tmr_g'range);
        Out_Data     : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) * Channels_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_fir_dec_ser_chpar_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Entity Name ***
    constant EntityName_c : string := "osh_fix_fir_dec_ser_chpar";

    -- *** Formats ***
    constant InFmt_c   : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant OutFmt_c  : FixFormat_t := cl_fix_format_from_string(OutFmt_g);
    constant CoefFmt_c : FixFormat_t := cl_fix_format_from_string(CoefFmt_g);
    constant MultFmt_c : FixFormat_t := cl_fix_mult_fmt(InFmt_c, CoefFmt_c);
    constant AccuFmt_c : FixFormat_t := (1, OutFmt_c.I + GuardBits_g, MultFmt_c.F);

    -- *** Port Widths ***
    constant InWidth_c  : natural := fixFmtWidthFromString(InFmt_g);
    constant OutWidth_c : natural := fixFmtWidthFromString(OutFmt_g);

    -- *** Pipeline Stage Constant ***
    constant AccuStage_c : natural := 4 + MultRegs_g;

    -- *** Memory Sizing ***
    constant DataMemDepthReq_c : natural := MaxTaps_g + MaxRatio_g;
    constant DataMemAddrBits_c : natural := log2Ceil(DataMemDepthReq_c);
    constant DataMemDepth_c    : natural := 2 ** DataMemAddrBits_c;
    constant CoefMemDepth_c    : natural := 2 ** log2Ceil(MaxTaps_g);

    -- *** Types ***
    subtype InData_t   is std_logic_vector(InWidth_c - 1 downto 0);
    subtype OutData_t  is std_logic_vector(OutWidth_c - 1 downto 0);
    subtype InWide_t   is std_logic_vector(InWidth_c * Channels_g - 1 downto 0);

    type InWide_a  is array (natural range <>) of InWide_t;
    type ChVec_t   is array (0 to Channels_g - 1) of InData_t;
    type OutVec_t  is array (0 to Channels_g - 1) of OutData_t;

    -- *** Two Process Record ***
    type TwoProcess_r is record
        -- Stage 0
        Vld          : std_logic_vector(0 to 1);
        InSig        : InWide_a(0 to 1);
        -- Stage 1 state
        TapWrAddr    : std_logic_vector(DataMemAddrBits_c - 1 downto 0);
        Tap0Addr     : std_logic_vector(DataMemAddrBits_c - 1 downto 0);
        DecCnt       : std_logic_vector(log2Ceil(MaxRatio_g) - 1 downto 0);
        TapCnt       : std_logic_vector(log2Ceil(MaxTaps_g) - 1 downto 0);
        -- Stage 2 state
        TapRdAddr_2  : std_logic_vector(DataMemAddrBits_c - 1 downto 0);
        CoefRdAddr_2 : std_logic_vector(log2Ceil(MaxTaps_g) - 1 downto 0);
        -- Pipeline control
        CalcOn       : std_logic_vector(1 to AccuStage_c);
        Last         : std_logic_vector(1 to AccuStage_c);
        First        : std_logic_vector(1 to AccuStage_c);
        -- Stage 3 state
        FirstTapLoop : std_logic;
        TapRdAddr_3  : std_logic_vector(DataMemAddrBits_c - 1 downto 0);
        ReplaceZero  : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : InWide_a) return InWide_a is
        variable Result_v : InWide_a(a'range);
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
            Vld          => tmrVote(Regs(0).Vld, Regs(1).Vld, Regs(2).Vld),
            InSig        => tmrVote(Regs(0).InSig, Regs(1).InSig, Regs(2).InSig),
            TapWrAddr    => tmrVote(Regs(0).TapWrAddr, Regs(1).TapWrAddr, Regs(2).TapWrAddr),
            Tap0Addr     => tmrVote(Regs(0).Tap0Addr, Regs(1).Tap0Addr, Regs(2).Tap0Addr),
            DecCnt       => tmrVote(Regs(0).DecCnt, Regs(1).DecCnt, Regs(2).DecCnt),
            TapCnt       => tmrVote(Regs(0).TapCnt, Regs(1).TapCnt, Regs(2).TapCnt),
            TapRdAddr_2  => tmrVote(Regs(0).TapRdAddr_2, Regs(1).TapRdAddr_2, Regs(2).TapRdAddr_2),
            CoefRdAddr_2 => tmrVote(Regs(0).CoefRdAddr_2, Regs(1).CoefRdAddr_2, Regs(2).CoefRdAddr_2),
            CalcOn       => tmrVote(Regs(0).CalcOn, Regs(1).CalcOn, Regs(2).CalcOn),
            Last         => tmrVote(Regs(0).Last, Regs(1).Last, Regs(2).Last),
            First        => tmrVote(Regs(0).First, Regs(1).First, Regs(2).First),
            FirstTapLoop => tmrVote(Regs(0).FirstTapLoop, Regs(1).FirstTapLoop, Regs(2).FirstTapLoop),
            TapRdAddr_3  => tmrVote(Regs(0).TapRdAddr_3, Regs(1).TapRdAddr_3, Regs(2).TapRdAddr_3),
            ReplaceZero  => tmrVote(Regs(0).ReplaceZero, Regs(1).ReplaceZero, Regs(2).ReplaceZero)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Component Connection Signals ***
    signal DataRamWrEna  : tmr_sl_t(Tmr_g'range);
    signal DataRamWrData : tmr_slv_t(Tmr_g'range)(InWidth_c * Channels_g - 1 downto 0);
    signal DataRamDout_3 : tmr_slv_t(Tmr_g'range)(InWidth_c * Channels_g - 1 downto 0);
    signal CoefRamDout_3 : tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);

    type OutVecTmr_t is array (natural range <>) of OutVec_t;

    signal ResizeData  : OutVecTmr_t(Tmr_g'range);
    signal ResizeValid : tmr_slv_t(Tmr_g'range)(0 to Channels_g - 1);

    type ChVecTmr_t is array (natural range <>) of ChVec_t;

    signal TapIn     : ChVecTmr_t(Tmr_g'range);
    signal AccuFirst : tmr_sl_t(Tmr_g'range);
    signal AccuLast  : tmr_sl_t(Tmr_g'range);

    -- *** Runtime Config Signals ***
    signal Cfg_Taps_I  : tmr_slv_t(Tmr_g'range)(log2Ceil(MaxTaps_g) - 1 downto 0);
    signal Cfg_Ratio_I : tmr_slv_t(Tmr_g'range)(log2Ceil(MaxRatio_g) - 1 downto 0);

    -- Registers that drive an instance
    signal CoefRdAddr_2 : tmr_slv_t(Tmr_g'range)(log2Ceil(MaxTaps_g) - 1 downto 0);
    signal TapWrAddr    : tmr_slv_t(Tmr_g'range)(DataMemAddrBits_c - 1 downto 0);
    signal TapRdAddr_2  : tmr_slv_t(Tmr_g'range)(DataMemAddrBits_c - 1 downto 0);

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
        report "osh_fix_fir_dec_ser_chpar_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
            v.CalcOn(2 to AccuStage_c) := c.CalcOn(1 to AccuStage_c - 1);
            v.Last(2 to AccuStage_c)   := c.Last(1 to AccuStage_c - 1);
            v.First(2 to AccuStage_c)  := c.First(1 to AccuStage_c - 1);

            -- *** Stage 0: Input Register ***
            v.Vld(0)   := In_Valid(copy);
            v.InSig(0) := In_Data(copy);

            -- *** Stage 1: Data RAM Write, Decimation & Calculation Control ***
            -- Advance tap write address when a new sample set was written
            if c.Vld(1) = '1' then
                v.TapWrAddr := std_logic_vector(unsigned(c.TapWrAddr) + 1);
            end if;

            -- Tap count decrement (guarded so it idles at zero)
            v.First(1) := '0';
            v.Last(1)  := '0';
            if unsigned(c.TapCnt) /= 0 then
                v.TapCnt := std_logic_vector(unsigned(c.TapCnt) - 1);
            else
                v.CalcOn(1) := '0';
            end if;

            -- Last tap of the calculation
            if unsigned(c.TapCnt) = 1 or unsigned(Cfg_Taps_I(copy)) = 0 then
                v.Last(1) := '1';
            end if;

            -- Start new calculation when a sample set arrives and the decimation phase elapsed
            if c.Vld(0) = '1' then
                if unsigned(c.DecCnt) = 0 then
                    v.Tap0Addr  := c.TapWrAddr;
                    v.TapCnt    := Cfg_Taps_I(copy);
                    v.CalcOn(1) := '1';
                    v.First(1)  := '1';
                    v.DecCnt    := Cfg_Ratio_I(copy);
                else
                    v.DecCnt := std_logic_vector(unsigned(c.DecCnt) - 1);
                end if;
            end if;

            -- *** Stage 2: Address Calculation ***
            v.TapRdAddr_2  := std_logic_vector(unsigned(c.Tap0Addr) - unsigned(c.TapCnt));
            v.CoefRdAddr_2 := c.TapCnt;

            -- *** Stage 3: Pipeline TapRdAddr (RAM data arrives next cycle) ***
            v.TapRdAddr_3 := c.TapRdAddr_2;

            -- Track when zero-replacement can be disabled
            if c.FirstTapLoop = '0' then
                v.ReplaceZero := '0';
            elsif c.CalcOn(3) = '1' then
                if c.First(3) = '1' and unsigned(c.TapRdAddr_3) <= unsigned(Cfg_Ratio_I(copy)) then
                    v.ReplaceZero  := '0';
                    v.FirstTapLoop := '0';
                elsif c.Last(3) = '1' then
                    v.ReplaceZero := '1';
                elsif unsigned(c.TapRdAddr_3) = 0 then
                    v.ReplaceZero := '0';
                end if;
            end if;

            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Output Assignment
        -------------------------------------------------------------------------------------------
        -- All channels share the same timing, channel 0 provides the valid
        Out_Valid(copy) <= ResizeValid(copy)(0);

        g_out : for i in 0 to Channels_g - 1 generate
            Out_Data(copy)(OutWidth_c * (i + 1) - 1 downto OutWidth_c * i) <= ResizeData(copy)(i);
        end generate;

        -------------------------------------------------------------------------------------------
        -- Multiplier Input MUX and Accumulator Control
        -------------------------------------------------------------------------------------------
        -- Replace unwritten RAM locations with zeros for bit-trueness at startup
        p_tap_in : process (all) is
        begin

            for i in 0 to Channels_g - 1 loop
                if r_vote(copy).ReplaceZero = '0' or unsigned(r_vote(copy).TapRdAddr_3) <= unsigned(Cfg_Ratio_I(copy)) then
                    TapIn(copy)(i) <= DataRamDout_3(copy)(InWidth_c * (i + 1) - 1 downto InWidth_c * i);
                else
                    TapIn(copy)(i) <= (others => '0');
                end if;
            end loop;

        end process;

        AccuFirst(copy) <= r_vote(copy).First(AccuStage_c);
        AccuLast(copy)  <= r_vote(copy).Last(AccuStage_c) and r_vote(copy).CalcOn(AccuStage_c);

        -------------------------------------------------------------------------------------------
        -- Configuration Assertions
        -------------------------------------------------------------------------------------------
        -- synthesis translate_off
        p_assert_cfg : process (Clk) is
        begin
            if rising_edge(Clk) then
                if Rst(copy) = '0' and In_Valid(copy) = '1' then
                    assert unsigned(Cfg_Taps(copy)) >= 1 or RuntimeCfg_g = false
                        report errorMessage(EntityName_c, "Cfg_Taps must be >= 1 (1 tap filter is not supported)")
                        severity error;
                end if;
            end if;
        end process;

        -- synthesis translate_on

        CoefRdAddr_2(copy) <= r_vote(copy).CoefRdAddr_2;

        DataRamWrEna(copy)  <= r_vote(copy).Vld(1);
        DataRamWrData(copy) <= r_vote(copy).InSig(1);

        TapWrAddr(copy)   <= r_vote(copy).TapWrAddr;
        TapRdAddr_2(copy) <= r_vote(copy).TapRdAddr_2;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Assertions
    -----------------------------------------------------------------------------------------------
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
                    r(i).Vld          <= (others => '0');
                    r(i).TapWrAddr    <= (others => '0');
                    r(i).DecCnt       <= (others => '0');
                    r(i).TapCnt       <= (others => '0');
                    r(i).CalcOn       <= (others => '0');
                    r(i).Last         <= (others => '0');
                    r(i).First        <= (others => '0');
                    r(i).ReplaceZero  <= '1';
                    r(i).FirstTapLoop <= '1';
                end if;
            end if;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Component Instantiations
    -----------------------------------------------------------------------------------------------
    -- *** Coefficient Storage (shared by all channels) ***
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

    -- *** Data RAM (Simple Dual Port, one wide word holding all channels) ***
    i_data_ram : entity work.osh_base_ram_sdp_core
        generic map (
            Depth_g       => DataMemDepth_c,
            Width_g       => InWidth_c * Channels_g,
            RdLatency_g   => 1,
            RamStyle_g    => DataMemStyle_g,
            RamBehavior_g => DataRamBehavior_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk     => Clk,
            Rst     => Rst,
            Wr_Addr => TapWrAddr,
            Wr_Ena  => DataRamWrEna,
            Wr_Data => DataRamWrData,
            Rd_Addr => TapRdAddr_2,
            Rd_Ena  => (others => '1'),
            Rd_Data => DataRamDout_3
        );

    -- *** Per-Channel Datapath: Multiplier, Accumulator and Output Resize ***
    g_channels : for i in 0 to Channels_g - 1 generate
        signal ChTap   : tmr_slv_t(Tmr_g'range)(InWidth_c - 1 downto 0);
        signal ChValid : tmr_sl_t(Tmr_g'range);
        signal ChData  : tmr_slv_t(Tmr_g'range)(OutWidth_c - 1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            ChTap(copy)          <= TapIn(copy)(i);
            ResizeValid(copy)(i) <= ChValid(copy);
            ResizeData(copy)(i)  <= ChData(copy);

        end generate;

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
                In_Tap     => ChTap,
                In_Coef    => CoefRamDout_3,
                Accu_First => AccuFirst,
                Accu_Last  => AccuLast,
                Out_Valid  => ChValid,
                Out_Data   => ChData
            );

    end generate;

end architecture;
