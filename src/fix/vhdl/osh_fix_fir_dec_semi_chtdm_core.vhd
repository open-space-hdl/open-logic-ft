---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a decimating FIR filter. It supports one or more channels (time-division-
-- multiplexed). All channels share the same coefficient set. The filter taps are computed
-- semi-parallel: Multipliers_g multiply-add operations are chained together in a classic MACC
-- chain and Taps_g/Multipliers_g cycles are used to compute one output sample.
--
-- The delay lines are stored in RAM and are NOT cleared by reset. After a reset (during operation)
-- the Flush interface must be used to zero the delay lines. After power-up the RAMs are zero
-- initialized, hence flushing is only required after resets that happen during operation.
--
-- Documentation: doc/fix/osh_fix_fir_dec_semi_chtdm.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_fir_dec_semi_chtdm of Open Logic.
-- Wrappers:
--   osh_fix_fir_dec_semi_chtdm       plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_fir_dec_semi_chtdm_dtmr  ports with suffix _0/_1/_2, distributed TMR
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
entity osh_fix_fir_dec_semi_chtdm_core is
    generic (
        -- Formats
        InFmt_g              : string;
        OutFmt_g             : string;
        CoefFmt_g            : string;
        Channels_g           : positive   := 1;
        Ratio_g              : positive   := 1;
        Taps_g               : positive;
        Multipliers_g        : positive;
        FullInpRateSupport_g : boolean    := false;
        GuardBits_g          : natural    := 1;
        Round_g              : string     := FixRound_Trunc_c;
        Saturate_g           : string     := FixSaturate_Warn_c;
        MultRegs_g           : positive   := 1;
        CoefInit_g           : string     := "0.0";
        CoefStorageType_g    : string     := "ROM";
        CoefRamReadback_g    : boolean    := false;
        CoefRamBehavior_g    : string     := "RBW";
        CoefMemStyle_g       : string     := "auto";
        DataRamBehavior_g    : string     := "RBW";
        DataMemStyle_g       : string     := "auto";
        Tmr_g                : tmr_mode_t := TmrNone_c;
        RamTmr_g             : boolean    := true  -- Only used for TmrDistributed_c
    -- Filter parameters
    -- Arithmetic
    -- Coefficient storage
    -- Data RAM
    );
    port (
        -- Control Ports
        Clk          : in    std_logic;
        Rst          : in    tmr_sl_t(Tmr_g'range);
        -- Coefficient Config Port
        Coef_Addr    : in    tmr_slv_t(Tmr_g'range)(log2Ceil(Taps_g) - 1 downto 0)                 := (others => (others => '0'));
        Coef_WrEna   : in    tmr_sl_t(Tmr_g'range)                                                 := (others => '0');
        Coef_WrData  : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0) := (others => (others => '0'));
        Coef_RdEna   : in    tmr_sl_t(Tmr_g'range)                                                 := (others => '0');
        Coef_RdData  : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);
        Coef_RdValid : out   tmr_sl_t(Tmr_g'range);
        -- Delay-Line Flushing Interface
        Flush_Ena    : in    tmr_sl_t(Tmr_g'range)                                                 := (others => '0');
        Flush_Done   : out   tmr_sl_t(Tmr_g'range);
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
architecture rtl of osh_fix_fir_dec_semi_chtdm_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Entity Name ***
    constant EntityName_c : string := "osh_fix_fir_dec_semi_chtdm";

    -- *** Formats ***
    constant InFmt_c   : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant OutFmt_c  : FixFormat_t := cl_fix_format_from_string(OutFmt_g);
    constant CoefFmt_c : FixFormat_t := cl_fix_format_from_string(CoefFmt_g);
    constant MultFmt_c : FixFormat_t := cl_fix_mult_fmt(InFmt_c, CoefFmt_c);
    -- Adder chain and accumulator format (matches the bit-true Python model). Intermediate sums may wrap,
    -- this does not affect the final result. A wider format would not fit the DSP cascade for many taps.
    constant AccuFmt_c : FixFormat_t := (1, OutFmt_c.I + GuardBits_g, MultFmt_c.F);

    -- *** Port Widths ***
    constant InWidth_c   : natural := fixFmtWidthFromString(InFmt_g);
    constant CoefWidth_c : natural := fixFmtWidthFromString(CoefFmt_g);
    constant OutWidth_c  : natural := fixFmtWidthFromString(OutFmt_g);

    -- *** Semi-Parallel Sizing ***
    constant TapsPerStage_c  : natural := integer(ceil(real(Taps_g) / real(Multipliers_g)));
    constant CyclesPerCalc_c : natural := TapsPerStage_c;
    constant CoefIdxBits_c   : natural := log2Ceil(TapsPerStage_c);

    -- *** Coefficient Memory Sizing (one block per multiplier holds only that lane's taps) ***
    constant CoefMemDepth_c : natural := max(2, 2 ** CoefIdxBits_c);
    constant CoefAddrBits_c : natural := log2Ceil(CoefMemDepth_c);

    -- *** Functions ***
    -- Extract the coefficient slice belonging to one MACC lane (stage) as an init string.
    function getStageInit (fullInit : string; stage : natural) return string is
        constant Coefs_c : RealArray_t                          := fromString(fullInit);
        variable Slice_v : RealArray_t(0 to TapsPerStage_c - 1) := (others => 0.0);
    begin

        for k in 0 to TapsPerStage_c - 1 loop
            if stage * TapsPerStage_c + k <= Coefs_c'high then
                Slice_v(k) := Coefs_c(stage * TapsPerStage_c + k);
            end if;
        end loop;

        return toString(Slice_v);
    end function;

    -- *** Data Memory Sizing (chained delay line, one RAM per multiplier) ***
    constant RamPerChPerStage_c : natural := 2 ** log2Ceil(TapsPerStage_c + Ratio_g + 1);
    constant TapSelBits_c       : natural := log2Ceil(RamPerChPerStage_c);
    -- At least 1 bit: a zero-width channel index would make numeric_std comparisons against
    -- "Channels_g - 1" return FALSE (null-array rule), which breaks the control flow for Channels_g=1.
    constant ChSelBits_c        : natural := max(1, log2Ceil(Channels_g));
    constant RamAddrBits_c      : natural := TapSelBits_c + ChSelBits_c;

    -- *** Pipeline Stage Constants ***
    -- Stage where the final MACC-chain output (spatial sum of all Multipliers_g lanes) is valid.
    -- Address registers are at stage 3..3+M-1, RAM read latency is 1 (data at stage 4..4+M-1) and
    -- each osh_fix_madd adds MultRegs_g+2 cycles of latency.
    constant SpatialStage_c : natural := Multipliers_g + MultRegs_g + 5;

    -- *** Types ***
    subtype InData_t   is std_logic_vector(InWidth_c - 1 downto 0);
    subtype CoefData_t is std_logic_vector(CoefWidth_c - 1 downto 0);
    subtype OutData_t  is std_logic_vector(OutWidth_c - 1 downto 0);

    type Data_a    is array (natural range <>) of InData_t;
    type TapAddr_a is array (natural range <>) of unsigned(TapSelBits_c - 1 downto 0);
    type Channel_a is array (natural range <>) of unsigned(ChSelBits_c - 1 downto 0);
    type RamAddr_a is array (natural range <>) of std_logic_vector(RamAddrBits_c - 1 downto 0);
    type CoefIdx_a is array (natural range <>) of std_logic_vector(CoefIdxBits_c - 1 downto 0);

    -- *** Two Process Record ***
    type TwoProcess_r is record
        -- Stage 0 (input)
        Vld            : std_logic_vector(0 to Multipliers_g);
        Data_0         : InData_t;
        DecCnt_0       : integer range 0 to Ratio_g - 1;
        ChCnt          : Channel_a(0 to Multipliers_g);
        TapUpdWrAddr_0 : unsigned(TapSelBits_c - 1 downto 0);
        -- Stage 1
        Data_1         : InData_t;
        CalcStartLoop  : std_logic;
        TapUpdAddr     : TapAddr_a(1 to Multipliers_g);
        -- Stage 2 (calculation loop control)
        CalcRunning    : std_logic_vector(2 to SpatialStage_c);
        CalcFirst      : std_logic_vector(2 to SpatialStage_c);
        CalcLast       : std_logic_vector(2 to SpatialStage_c);
        CalcCycLeft_2  : integer range 0 to CyclesPerCalc_c - 1;
        CalcChannel_2  : unsigned(ChSelBits_c - 1 downto 0);
        CalcFirstTap_2 : unsigned(TapSelBits_c - 1 downto 0);
        CoefRdIdx_2    : unsigned(CoefIdxBits_c - 1 downto 0);
        TapRdAddr_2    : unsigned(TapSelBits_c - 1 downto 0);
        -- Stage 3..3+M-1 (staggered address pipelines feeding the lanes)
        CoefRdAddr     : CoefIdx_a(3 to Multipliers_g + 2);
        TapRdAddr      : RamAddr_a(3 to Multipliers_g + 2);
        -- Chain between the data memories
        DataChain      : Data_a(2 to Multipliers_g);
        -- Output side
        OutChCnt       : natural range 0 to Channels_g - 1;
        Out_Valid      : std_logic;
        Out_Last       : std_logic;
        Out_Data       : OutData_t;
        -- Delay-line flushing
        FlushActive    : std_logic;
        FlushAddr      : std_logic_vector(RamAddrBits_c - 1 downto 0);
        FlushDone      : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Channel_a) return Channel_a is
        variable Result_v : Channel_a(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : TapAddr_a) return TapAddr_a is
        variable Result_v : TapAddr_a(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : CoefIdx_a) return CoefIdx_a is
        variable Result_v : CoefIdx_a(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : RamAddr_a) return RamAddr_a is
        variable Result_v : RamAddr_a(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Data_a) return Data_a is
        variable Result_v : Data_a(a'range);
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
            Vld            => tmrVote(Regs(0).Vld, Regs(1).Vld, Regs(2).Vld),
            Data_0         => tmrVote(Regs(0).Data_0, Regs(1).Data_0, Regs(2).Data_0),
            DecCnt_0       => tmrVote(Regs(0).DecCnt_0, Regs(1).DecCnt_0, Regs(2).DecCnt_0),
            ChCnt          => tmrVote(Regs(0).ChCnt, Regs(1).ChCnt, Regs(2).ChCnt),
            TapUpdWrAddr_0 => tmrVote(Regs(0).TapUpdWrAddr_0, Regs(1).TapUpdWrAddr_0, Regs(2).TapUpdWrAddr_0),
            Data_1         => tmrVote(Regs(0).Data_1, Regs(1).Data_1, Regs(2).Data_1),
            CalcStartLoop  => tmrVote(Regs(0).CalcStartLoop, Regs(1).CalcStartLoop, Regs(2).CalcStartLoop),
            TapUpdAddr     => tmrVote(Regs(0).TapUpdAddr, Regs(1).TapUpdAddr, Regs(2).TapUpdAddr),
            CalcRunning    => tmrVote(Regs(0).CalcRunning, Regs(1).CalcRunning, Regs(2).CalcRunning),
            CalcFirst      => tmrVote(Regs(0).CalcFirst, Regs(1).CalcFirst, Regs(2).CalcFirst),
            CalcLast       => tmrVote(Regs(0).CalcLast, Regs(1).CalcLast, Regs(2).CalcLast),
            CalcCycLeft_2  => tmrVote(Regs(0).CalcCycLeft_2, Regs(1).CalcCycLeft_2, Regs(2).CalcCycLeft_2),
            CalcChannel_2  => tmrVote(Regs(0).CalcChannel_2, Regs(1).CalcChannel_2, Regs(2).CalcChannel_2),
            CalcFirstTap_2 => tmrVote(Regs(0).CalcFirstTap_2, Regs(1).CalcFirstTap_2, Regs(2).CalcFirstTap_2),
            CoefRdIdx_2    => tmrVote(Regs(0).CoefRdIdx_2, Regs(1).CoefRdIdx_2, Regs(2).CoefRdIdx_2),
            TapRdAddr_2    => tmrVote(Regs(0).TapRdAddr_2, Regs(1).TapRdAddr_2, Regs(2).TapRdAddr_2),
            CoefRdAddr     => tmrVote(Regs(0).CoefRdAddr, Regs(1).CoefRdAddr, Regs(2).CoefRdAddr),
            TapRdAddr      => tmrVote(Regs(0).TapRdAddr, Regs(1).TapRdAddr, Regs(2).TapRdAddr),
            DataChain      => tmrVote(Regs(0).DataChain, Regs(1).DataChain, Regs(2).DataChain),
            OutChCnt       => tmrVote(Regs(0).OutChCnt, Regs(1).OutChCnt, Regs(2).OutChCnt),
            Out_Valid      => tmrVote(Regs(0).Out_Valid, Regs(1).Out_Valid, Regs(2).Out_Valid),
            Out_Last       => tmrVote(Regs(0).Out_Last, Regs(1).Out_Last, Regs(2).Out_Last),
            Out_Data       => tmrVote(Regs(0).Out_Data, Regs(1).Out_Data, Regs(2).Out_Data),
            FlushActive    => tmrVote(Regs(0).FlushActive, Regs(1).FlushActive, Regs(2).FlushActive),
            FlushAddr      => tmrVote(Regs(0).FlushAddr, Regs(1).FlushAddr, Regs(2).FlushAddr),
            FlushDone      => tmrVote(Regs(0).FlushDone, Regs(1).FlushDone, Regs(2).FlushDone)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Component Connection Signals ***
    type CoefData_a is array (natural range <>) of CoefData_t;

    type DataTmr_t is array (natural range <>) of Data_a(1 to Multipliers_g);

    signal DataInChain : DataTmr_t(Tmr_g'range);
    signal ChainNext   : DataTmr_t(Tmr_g'range);
    signal MacValid    : tmr_slv_t(Tmr_g'range)(Multipliers_g - 1 downto 0);
    signal MacTap      : tmr_slv_t(Tmr_g'range)(Multipliers_g * InWidth_c - 1 downto 0);
    signal MacCoef     : tmr_slv_t(Tmr_g'range)(Multipliers_g * CoefWidth_c - 1 downto 0);
    signal AccuEna     : tmr_sl_t(Tmr_g'range);
    signal AccuFirst   : tmr_sl_t(Tmr_g'range);
    signal AccuLast    : tmr_sl_t(Tmr_g'range);
    signal ResizeData  : tmr_slv_t(Tmr_g'range)(OutWidth_c - 1 downto 0);
    signal ResizeValid : tmr_sl_t(Tmr_g'range);

    type CoefDataTmr_t is array (natural range <>) of CoefData_a(0 to Multipliers_g - 1);

    signal CfgRdData  : CoefDataTmr_t(Tmr_g'range);
    signal CfgRdValid : tmr_slv_t(Tmr_g'range)(0 to Multipliers_g - 1);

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
        report "osh_fix_fir_dec_semi_chtdm_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
    -- synthesis translate_off
    assert Ratio_g >= 1
        report errorMessage(EntityName_c, "Ratio_g must be >= 1.")
        severity error;
    -- synthesis translate_on

    -- synthesis translate_off
    assert Taps_g >= 2
        report errorMessage(EntityName_c, "Taps_g must be >= 2.")
        severity error;
    -- synthesis translate_on

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v        : TwoProcess_r;
            variable StartLoop_v : boolean;
        begin
            c := r_vote(copy);
            v := c;

            -- *** Pipe Handling ***
            v.Vld(1 to Multipliers_g)            := c.Vld(0 to Multipliers_g - 1);
            v.ChCnt(1 to Multipliers_g)          := c.ChCnt(0 to Multipliers_g - 1);
            v.TapUpdAddr(2 to Multipliers_g)     := c.TapUpdAddr(1 to Multipliers_g - 1);
            v.CoefRdAddr(4 to Multipliers_g + 2) := c.CoefRdAddr(3 to Multipliers_g + 1);
            v.TapRdAddr(4 to Multipliers_g + 2)  := c.TapRdAddr(3 to Multipliers_g + 1);
            v.CalcRunning(3 to SpatialStage_c)   := c.CalcRunning(2 to SpatialStage_c - 1);
            v.CalcFirst(3 to SpatialStage_c)     := c.CalcFirst(2 to SpatialStage_c - 1);
            v.CalcLast(3 to SpatialStage_c)      := c.CalcLast(2 to SpatialStage_c - 1);

            -- *** Stage 0: Input Register, Channel and Decimation Counters ***
            v.Vld(0) := In_Valid(copy);
            v.Data_0 := In_Data(copy);
            if c.Vld(0) = '1' then
                if c.ChCnt(0) = Channels_g - 1 or Channels_g = 1 then
                    v.ChCnt(0) := (others => '0');
                    if c.DecCnt_0 = 0 then
                        v.DecCnt_0 := Ratio_g - 1;
                    else
                        v.DecCnt_0 := c.DecCnt_0 - 1;
                    end if;
                    v.TapUpdWrAddr_0 := c.TapUpdWrAddr_0 + 1;
                else
                    v.ChCnt(0) := c.ChCnt(0) + 1;
                end if;
            end if;

            -- *** Stage 1: Start Calculation, Data-RAM Write/Read Address for the Chain ***
            v.Data_1        := c.Data_0;
            v.CalcStartLoop := '0';
            if c.Vld(0) = '1' and c.DecCnt_0 = 0 and (c.ChCnt(0) = Channels_g - 1 or Channels_g = 1) then
                v.CalcStartLoop := '1';
            end if;
            -- On write cycles the newest sample is written (and its old value read for the chain).
            if c.Vld(0) = '1' then
                v.TapUpdAddr(1) := c.TapUpdWrAddr_0;
            -- In between the chain read address is offset to keep delivering delayed samples.
            elsif not FullInpRateSupport_g then
                v.TapUpdAddr(1) := c.TapUpdWrAddr_0 - TapsPerStage_c;
            end if;

            -- *** Stage 2: Calculation Loop (cycles per channel, channel sequencing) ***
            v.CalcFirst(2) := '0';
            v.CalcLast(2)  := '0';
            StartLoop_v    := false;

            if c.CalcStartLoop = '1' then
                v.CalcChannel_2  := (others => '0');
                v.CalcFirstTap_2 := c.TapUpdAddr(1);
                v.TapRdAddr_2    := c.TapUpdAddr(1);
                v.CalcRunning(2) := '1';
                StartLoop_v      := true;
            elsif c.CalcRunning(2) = '1' then
                v.CoefRdIdx_2 := c.CoefRdIdx_2 - 1;
                v.TapRdAddr_2 := c.TapRdAddr_2 + 1;
                if c.CalcCycLeft_2 <= 1 then
                    v.CalcLast(2) := '1';
                end if;
                if c.CalcCycLeft_2 /= 0 then
                    v.CalcCycLeft_2 := c.CalcCycLeft_2 - 1;
                end if;
            end if;

            -- After the last cycle of a channel calculation ...
            if (c.CalcLast(2) = '1') and (c.CalcRunning(2) = '1') then
                v.CalcLast(2) := '0';
                -- ... start next channel if the current one was not the last one
                if (c.CalcChannel_2 /= Channels_g - 1) and (Channels_g /= 1) then
                    v.CalcChannel_2 := c.CalcChannel_2 + 1;
                    v.TapRdAddr_2   := c.CalcFirstTap_2;
                    StartLoop_v     := true;
                -- ... otherwise finish the calculation loop
                elsif c.CalcStartLoop = '0' then
                    v.CalcRunning(2) := '0';
                end if;
            end if;

            -- Shared start-of-channel behavior
            if StartLoop_v then
                v.CalcFirst(2)  := '1';
                v.CalcCycLeft_2 := CyclesPerCalc_c - 1;
                v.CoefRdIdx_2   := to_unsigned(TapsPerStage_c - 1, v.CoefRdIdx_2'length);
                if Taps_g <= Multipliers_g then
                    v.CalcLast(2) := '1';
                end if;
            end if;

            -- *** Stage 3: Address Registers Feeding the Lanes ***
            v.CoefRdAddr(3) := std_logic_vector(c.CoefRdIdx_2);
            v.TapRdAddr(3)  := std_logic_vector(c.CalcChannel_2) &
                               std_logic_vector(c.TapRdAddr_2 - TapsPerStage_c + 1);

            -- *** Delay-Line Flushing (outside of the calculation pipeline) ***
            v.FlushDone := '0';
            if Flush_Ena(copy) = '1' then
                v.FlushActive := '1';
                v.FlushAddr   := (others => '0');
            elsif signed(c.FlushAddr) = -1 then
                v.FlushActive := '0';
                v.FlushDone   := '1';
                v.FlushAddr   := (others => '0');
            elsif c.FlushActive = '1' then
                v.FlushAddr := std_logic_vector(unsigned(c.FlushAddr) + 1);
            end if;

            -- *** Registers of the Chain between the Data Memories ***
            v.DataChain := ChainNext(copy)(1 to Multipliers_g - 1);

            -- *** Output: capture result from osh_fix_resize and track TDM channel ***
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
        Out_Valid(copy)  <= r_vote(copy).Out_Valid;
        Out_Data(copy)   <= r_vote(copy).Out_Data;
        Out_Last(copy)   <= r_vote(copy).Out_Last;
        Flush_Done(copy) <= r_vote(copy).FlushDone;

        -- Coefficient readback: mux the response from the lane owning the addressed tap. Only that lane
        -- asserts its Cfg_RdValid, so a valid-masked OR selects the correct data.
        p_coef_rdbk : process (all) is
        begin
            Coef_RdData(copy)  <= (others => 'X');
            Coef_RdValid(copy) <= '0';

            for m in 0 to Multipliers_g - 1 loop
                if CfgRdValid(copy)(m) = '1' then
                    Coef_RdData(copy)  <= CfgRdData(copy)(m);
                    Coef_RdValid(copy) <= '1';
                end if;
            end loop;

        end process;

        -------------------------------------------------------------------------------------------
        -- Input TDM / Processing-Power Assertions
        -------------------------------------------------------------------------------------------
        -- synthesis translate_off
        p_assert : process (Clk) is
            variable ChCnt_v : natural range 0 to Channels_g - 1;
        begin
            if rising_edge(Clk) then
                if Rst(copy) = '1' then
                    ChCnt_v := 0;
                else
                    -- Check processing power (Multipliers_g must be large enough for the data rate)
                    if r_vote(copy).CalcStartLoop = '1' then
                        assert (r_vote(copy).CalcRunning(2) = '0') or
                               ((r_vote(copy).CalcChannel_2 = Channels_g - 1) and (r_vote(copy).CalcLast(2) = '1'))
                            report errorMessage(EntityName_c,
                                   "Insufficient processing power - increase Multipliers_g or Ratio_g.")
                            severity error;
                    end if;

                    -- Without full input rate support, In_Valid must not be high on two consecutive cycles
                    if not FullInpRateSupport_g then
                        assert not (In_Valid(copy) = '1' and r_vote(copy).Vld(0) = '1')
                            report errorMessage(EntityName_c,
                                   "In_Valid asserted on two consecutive cycles requires FullInpRateSupport_g = true.")
                            severity error;
                    end if;

                    -- Check TDM framing
                    if In_Valid(copy) = '1' then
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
            end if;
        end process;

        -- synthesis translate_on

        -------------------------------------------------------------------------------------------
        -- Multiply-Accumulate Lanes and Output Resize
        -------------------------------------------------------------------------------------------
        AccuEna(copy)   <= r_vote(copy).CalcRunning(SpatialStage_c);
        AccuFirst(copy) <= r_vote(copy).CalcFirst(SpatialStage_c);
        AccuLast(copy)  <= r_vote(copy).CalcLast(SpatialStage_c);

        -------------------------------------------------------------------------------------------
        -- Data and Coefficient Memories (one of each per lane)
        -------------------------------------------------------------------------------------------
        DataInChain(copy) <= r_vote(copy).Data_1 & r_vote(copy).DataChain;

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
                    r(i).Vld            <= (others => '0');
                    r(i).DecCnt_0       <= 0;
                    r(i).ChCnt(0)       <= (others => '0');
                    r(i).TapUpdWrAddr_0 <= (others => '0');
                    r(i).CalcStartLoop  <= '0';
                    r(i).CalcRunning    <= (others => '0');
                    r(i).CalcFirst      <= (others => '0');
                    r(i).CalcLast       <= (others => '0');
                    r(i).OutChCnt       <= 0;
                    r(i).Out_Valid      <= '0';
                    r(i).Out_Last       <= '0';
                    r(i).FlushActive    <= '0';
                    r(i).FlushDone      <= '0';
                end if;
            end if;
        end process;

    end generate;

    i_macc : entity work.osh_fix_private_fir_semi_core
        generic map (
            InFmt_g       => InFmt_g,
            CoefFmt_g     => CoefFmt_g,
            AccuFmt_g     => to_string(AccuFmt_c),
            OutFmt_g      => OutFmt_g,
            Round_g       => Round_g,
            Saturate_g    => Saturate_g,
            Multipliers_g => Multipliers_g,
            MultRegs_g    => MultRegs_g,
            Tmr_g         => Tmr_g
        )
        port map (
            Clk        => Clk,
            Rst        => Rst,
            In_Valid   => MacValid,
            In_Tap     => MacTap,
            In_Coef    => MacCoef,
            Accu_Ena   => AccuEna,
            Accu_First => AccuFirst,
            Accu_Last  => AccuLast,
            Out_Valid  => ResizeValid,
            Out_Data   => ResizeData
        );

    g_mac : for i in 0 to Multipliers_g - 1 generate
        -- Global tap indices of this lane. Constants instead of inline products: QuestaSim 2024.3
        -- with +cover evaluates "unsigned(Coef_Addr) >= i * TapsPerStage_c" to false for i = 0.
        constant LaneFirstTap_c : natural := i * TapsPerStage_c;
        constant LaneEndTap_c   : natural := (i + 1) * TapsPerStage_c;

        signal DataWrAddr  : tmr_slv_t(Tmr_g'range)(RamAddrBits_c - 1 downto 0);
        signal DataWr      : tmr_sl_t(Tmr_g'range);
        signal DataDin     : tmr_slv_t(Tmr_g'range)(InWidth_c - 1 downto 0);
        signal RamRdData   : tmr_slv_t(Tmr_g'range)(InWidth_c - 1 downto 0);
        signal TapData     : tmr_slv_t(Tmr_g'range)(InWidth_c - 1 downto 0);
        signal CoefData    : tmr_slv_t(Tmr_g'range)(CoefWidth_c - 1 downto 0);
        signal CoefRdAddr  : tmr_slv_t(Tmr_g'range)(CoefAddrBits_c - 1 downto 0);
        signal CfgAddr     : tmr_slv_t(Tmr_g'range)(CoefAddrBits_c - 1 downto 0);
        signal CfgSel      : tmr_sl_t(Tmr_g'range);
        signal CfgWrEna    : tmr_sl_t(Tmr_g'range);
        signal CfgRdEna    : tmr_sl_t(Tmr_g'range);
        signal TapRdAddr   : tmr_slv_t(Tmr_g'range)(RamAddrBits_c - 1 downto 0);
        signal ChainIn     : tmr_slv_t(Tmr_g'range)(InWidth_c - 1 downto 0);
        signal ChainVld    : tmr_sl_t(Tmr_g'range);
        signal LaneRdData  : tmr_slv_t(Tmr_g'range)(CoefWidth_c - 1 downto 0);
        signal LaneRdValid : tmr_sl_t(Tmr_g'range);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- Inputs of the multiply-accumulate lane
            MacValid(copy)(i)                                               <= r_vote(copy).CalcRunning(i + 4);
            MacTap(copy)((i + 1) * InWidth_c - 1 downto i * InWidth_c)      <= TapData(copy);
            MacCoef(copy)((i + 1) * CoefWidth_c - 1 downto i * CoefWidth_c) <= CoefData(copy);

            ---------------------------------------------------------------------------------------
            -- Data RAM (chained delay line, port A writes and reads for the chain)
            ---------------------------------------------------------------------------------------
            TapRdAddr(copy) <= r_vote(copy).TapRdAddr(i + 3);
            ChainIn(copy)   <= DataInChain(copy)(i + 1);
            ChainVld(copy)  <= r_vote(copy).Vld(i + 1);

            DataWrAddr(copy) <= r_vote(copy).FlushAddr                                                       when r_vote(copy).FlushActive = '1' else
                                std_logic_vector(r_vote(copy).ChCnt(i + 1)) & std_logic_vector(r_vote(copy).TapUpdAddr(i + 1));
            DataWr(copy)     <= '1' when r_vote(copy).FlushActive = '1' else r_vote(copy).Vld(i + 1);
            DataDin(copy)    <= (others => '0') when r_vote(copy).FlushActive = '1' else DataInChain(copy)(i + 1);

            g_nofullrate : if not FullInpRateSupport_g generate
                ChainNext(copy)(i + 1) <= RamRdData(copy);
            end generate;

            ---------------------------------------------------------------------------------------
            -- Coefficient Storage (this lane holds only its own block of taps)
            ---------------------------------------------------------------------------------------
            -- Read address = local within-lane tap index (0 .. TapsPerStage-1)
            CoefRdAddr(copy) <= std_logic_vector(resize(unsigned(r_vote(copy).CoefRdAddr(i + 3)), CoefAddrBits_c));
            -- Config accesses are routed to the lane owning the addressed global tap index
            CfgSel(copy)   <= '1' when (unsigned(Coef_Addr(copy)) >= LaneFirstTap_c) and
                                       (unsigned(Coef_Addr(copy)) < LaneEndTap_c) else
                              '0';
            CfgAddr(copy)  <= std_logic_vector(resize(unsigned(Coef_Addr(copy)) - LaneFirstTap_c, CoefAddrBits_c));
            CfgWrEna(copy) <= Coef_WrEna(copy) and CfgSel(copy);
            CfgRdEna(copy) <= Coef_RdEna(copy) and CfgSel(copy);

            CfgRdData(copy)(i)  <= LaneRdData(copy);
            CfgRdValid(copy)(i) <= LaneRdValid(copy);

        end generate;

        i_data_ram : entity work.osh_base_ram_tdp_core
            generic map (
                Depth_g       => 2 ** RamAddrBits_c,
                Width_g       => InWidth_c,
                RdLatency_g   => 1,
                RamStyle_g    => DataMemStyle_g,
                RamBehavior_g => DataRamBehavior_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                A_Clk    => Clk,
                A_Addr   => DataWrAddr,
                A_WrEna  => DataWr,
                A_WrData => DataDin,
                A_RdData => RamRdData,
                B_Clk    => Clk,
                B_Addr   => TapRdAddr,
                B_WrEna  => (others => '0'),
                B_RdData => TapData
            );

        -- Chain delay: register the port-A read output (or a dedicated delay for full input rate)
        g_fullrate : if FullInpRateSupport_g generate
            signal FullRateDel : tmr_slv_t(Tmr_g'range)(InWidth_c - 1 downto 0);
        begin

            i_tapdelay : entity work.osh_base_delay_core
                generic map (
                    Width_g       => InWidth_c,
                    Delay_g       => Channels_g * TapsPerStage_c,
                    RstState_g    => true,
                    RamBehavior_g => DataRamBehavior_g,
                    RamStyle_g    => DataMemStyle_g,
                    Tmr_g         => Tmr_g,
                    RamTmr_g      => RamTmr_g
                )
                port map (
                    Clk      => Clk,
                    Rst      => Rst,
                    In_Data  => ChainIn,
                    In_Valid => ChainVld,
                    Out_Data => FullRateDel
                );

            g_copy : for copy in Tmr_g'range generate

                ChainNext(copy)(i + 1) <= FullRateDel(copy);

            end generate;

        end generate;

        i_coef : entity work.osh_fix_coef_storage_core
            generic map (
                Depth_g       => CoefMemDepth_c,
                Fmt_g         => CoefFmt_g,
                Init_g        => getStageInit(CoefInit_g, i),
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
                Cfg_Addr     => CfgAddr,
                Cfg_WrEna    => CfgWrEna,
                Cfg_WrData   => Coef_WrData,
                Cfg_RdEna    => CfgRdEna,
                Cfg_RdData   => LaneRdData,
                Cfg_RdValid  => LaneRdValid,
                Coef_Addr    => CoefRdAddr,
                Coef_RdEna   => (others => '1'),
                Coef_RdData  => CoefData,
                Coef_RdValid => open
            );

    end generate;

end architecture;
