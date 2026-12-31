---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a decimating FIR filter with one multiplier per tap. It supports one or
-- more channels (time-division-multiplexed) and can process one input sample on every clock cycle.
--
-- Documentation: doc/fix/osh_fix_fir_dec_par_chtdm.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_fir_dec_par_chtdm of Open Logic.
-- Wrappers:
--   osh_fix_fir_dec_par_chtdm        plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_fir_dec_par_chtdm_dtmr   ports with suffix _0/_1/_2, distributed TMR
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
entity osh_fix_fir_dec_par_chtdm_core is
    generic (
        -- Formats
        InFmt_g           : string;
        OutFmt_g          : string;
        CoefFmt_g         : string;
        Channels_g        : positive   := 1;
        Ratio_g           : positive   := 1;
        Taps_g            : positive;
        IsSymmetric_g     : boolean    := false;
        GuardBits_g       : natural    := 1;
        Round_g           : string     := FixRound_Trunc_c;
        Saturate_g        : string     := FixSaturate_Warn_c;
        MultRegs_g        : positive   := 1;
        CoefInit_g        : string     := "0.0";
        CoefWritable_g    : boolean    := false;
        DataRamBehavior_g : string     := "RBW";
        DataMemStyle_g    : string     := "auto";
        Tmr_g             : tmr_mode_t := TmrNone_c;
        RamTmr_g          : boolean    := true  -- Only used for TmrDistributed_c
    -- Filter parameters
    -- Arithmetic
    -- Coefficients
    -- Data delay lines (multi-channel only)
    );
    port (
        -- Control Ports
        Clk         : in    std_logic;
        Rst         : in    tmr_sl_t(Tmr_g'range);
        -- Coefficient Config Port
        Coef_Addr   : in    tmr_slv_t(Tmr_g'range)(log2Ceil(Taps_g) - 1 downto 0)                 := (others => (others => '0'));
        Coef_WrEna  : in    tmr_sl_t(Tmr_g'range)                                                 := (others => '0');
        Coef_WrData : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(CoefFmt_g) - 1 downto 0) := (others => (others => '0'));
        -- Input
        In_Valid    : in    tmr_sl_t(Tmr_g'range);
        In_Data     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Last     : in    tmr_sl_t(Tmr_g'range)                                                 := (others => '0');
        -- Output
        Out_Valid   : out   tmr_sl_t(Tmr_g'range);
        Out_Data    : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);
        Out_Last    : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_fir_dec_par_chtdm_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Entity Name ***
    constant EntityName_c : string := "osh_fix_fir_dec_par_chtdm";

    -- *** Formats ***
    constant InFmt_c   : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant OutFmt_c  : FixFormat_t := cl_fix_format_from_string(OutFmt_g);
    constant CoefFmt_c : FixFormat_t := cl_fix_format_from_string(CoefFmt_g);
    constant MultFmt_c : FixFormat_t := cl_fix_mult_fmt(InFmt_c, CoefFmt_c);
    -- Adder chain format (matches the bit-true Python model). Intermediate sums may wrap, this does not
    -- affect the final result. A wider format would not fit the DSP cascade for many taps.
    constant AccuFmt_c : FixFormat_t := (1, OutFmt_c.I + GuardBits_g, MultFmt_c.F);

    -- *** Tap Stages ***
    -- Symmetric filters share one multiplier between two taps. For an odd number of taps, the center tap
    -- has a multiplier of its own.
    constant Stages_c : positive := choose(IsSymmetric_g, (Taps_g + 1) / 2, Taps_g);

    -- *** Types ***
    subtype InData_t   is std_logic_vector(cl_fix_width(InFmt_c) - 1 downto 0);
    subtype CoefData_t is std_logic_vector(cl_fix_width(CoefFmt_c) - 1 downto 0);

    type InData_a   is array (natural range <>) of InData_t;
    type CoefData_a is array (natural range <>) of CoefData_t;

    -- *** Functions ***
    -- Taps not specified in the initialization string are initialized to zero
    function getCoefInit return CoefData_a is
        constant InitReal_c : RealArray_t                 := fromString(CoefInit_g);
        variable Coefs_v    : CoefData_a(0 to Taps_g - 1) := (others => (others => '0'));
    begin

        for i in 0 to Taps_g - 1 loop
            if i <= InitReal_c'high then
                Coefs_v(i) := cl_fix_from_real(InitReal_c(i), CoefFmt_c);
            end if;
        end loop;

        return Coefs_v;
    end function;

    constant CoefInit_c : CoefData_a(0 to Taps_g - 1) := getCoefInit;

    -- A multiplier is only required if the coefficient can be different from zero
    function tapRequiresMult (tap : natural) return boolean is
    begin
        return CoefWritable_g or unsigned(CoefInit_c(tap)) /= 0;
    end function;

    constant InWidth_c   : natural := cl_fix_width(InFmt_c);
    constant CoefWidth_c : natural := cl_fix_width(CoefFmt_c);

    -- *** Two Process Record ***
    type TwoProcess_r is record
        -- Valid of the stages, delayed by one clock cycle per stage
        TapValid : std_logic_vector(1 to Stages_c - 1);
        -- Decimation
        ChCnt    : natural range 0 to Channels_g - 1;
        DecCnt   : natural range 0 to Ratio_g - 1;
        -- Output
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
            TapValid => tmrVote(Regs(0).TapValid, Regs(1).TapValid, Regs(2).TapValid),
            ChCnt    => tmrVote(Regs(0).ChCnt, Regs(1).ChCnt, Regs(2).ChCnt),
            DecCnt   => tmrVote(Regs(0).DecCnt, Regs(1).DecCnt, Regs(2).DecCnt),
            OutChCnt => tmrVote(Regs(0).OutChCnt, Regs(1).OutChCnt, Regs(2).OutChCnt)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Signals ***
    -- Stage inputs, TapValid(i) belongs to stage i
    signal TapValid   : tmr_slv_t(Tmr_g'range)(0 to Stages_c - 1);
    signal PipeValid  : tmr_slv_t(Tmr_g'range)(Stages_c - 1 downto 0);
    signal PipeA      : tmr_slv_t(Tmr_g'range)(Stages_c * InWidth_c - 1 downto 0);
    signal PipeC      : tmr_slv_t(Tmr_g'range)(Stages_c * InWidth_c - 1 downto 0);
    signal PipeCoefWe : tmr_slv_t(Tmr_g'range)(Stages_c - 1 downto 0);
    signal PipeCoef   : tmr_slv_t(Tmr_g'range)(Stages_c * CoefWidth_c - 1 downto 0);
    signal PipeACasc  : tmr_slv_t(Tmr_g'range)(Stages_c * InWidth_c - 1 downto 0);

    type InDataTmr_t is array (natural range <>) of InData_a(0 to Taps_g - 1);

    -- Folded delay line (symmetric only), DelayLine(i) is the input delayed by i samples per channel
    signal DelayLine : InDataTmr_t(Tmr_g'range);

    type CoefDataTmr_t is array (natural range <>) of CoefData_a(0 to Stages_c - 1);

    -- Coefficients
    signal CoefData    : CoefDataTmr_t(Tmr_g'range);
    signal CoefWe      : tmr_slv_t(Tmr_g'range)(0 to Stages_c - 1);
    -- Output of the adder chain
    signal ChainValid  : tmr_sl_t(Tmr_g'range);
    signal DecEna      : tmr_sl_t(Tmr_g'range);
    signal PipeOut_Vld : tmr_sl_t(Tmr_g'range);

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
        report "osh_fix_fir_dec_par_chtdm_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
    assert Taps_g >= 2
        report errorMessage(EntityName_c, "Taps_g must be >= 2.")
        severity error;
    -- synthesis translate_on

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- Check symmetry of fixed coefficients (after quantization to CoefFmt_g)
        -- synthesis translate_off
        g_check_symmetry : if IsSymmetric_g and not CoefWritable_g generate

            g_tap : for i in 0 to Taps_g / 2 - 1 generate
                assert CoefInit_c(i) = CoefInit_c(Taps_g - 1 - i)
                    report errorMessage(EntityName_c, "IsSymmetric_g=true but coefficients of taps " &
                           integer'image(i) & " and " & integer'image(Taps_g - 1 - i) & " differ.")
                    severity error;
            end generate;

        end generate;

        -- synthesis translate_on

        -- Check TDM framing
        -- synthesis translate_off
        p_assert : process (Clk) is
            variable ChCnt_v : natural range 0 to Channels_g - 1;
        begin
            if rising_edge(Clk) then
                if Rst(copy) = '1' then
                    ChCnt_v := 0;
                elsif In_Valid(copy) = '1' then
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

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            -- *** Valid of the Stages ***
            v.TapValid := TapValid(copy)(0 to Stages_c - 2);

            -- *** Decimation ***
            if ChainValid(copy) = '1' then
                if c.ChCnt = Channels_g - 1 then
                    v.ChCnt := 0;
                    if c.DecCnt = Ratio_g - 1 then
                        v.DecCnt := 0;
                    else
                        v.DecCnt := c.DecCnt + 1;
                    end if;
                else
                    v.ChCnt := c.ChCnt + 1;
                end if;
            end if;

            -- *** Output Channel Counter ***
            if PipeOut_Vld(copy) = '1' then
                if c.OutChCnt = Channels_g - 1 then
                    v.OutChCnt := 0;
                else
                    v.OutChCnt := c.OutChCnt + 1;
                end if;
            end if;

            r_next(copy) <= v;
        end process;

        TapValid(copy)(0)                 <= In_Valid(copy);
        TapValid(copy)(1 to Stages_c - 1) <= r_vote(copy).TapValid;

        DecEna(copy) <= '1' when r_vote(copy).DecCnt = 0 else '0';

        Out_Valid(copy) <= PipeOut_Vld(copy);
        Out_Last(copy)  <= PipeOut_Vld(copy) when r_vote(copy).OutChCnt = Channels_g - 1 else '0';

        -------------------------------------------------------------------------------------------
        -- Coefficients
        -------------------------------------------------------------------------------------------
        -- Fixed coefficients: Constants inside of the MACC chain
        g_coef_fixed : if not CoefWritable_g generate
            CoefData(copy) <= (others => (others => '0'));
            CoefWe(copy)   <= (others => '0');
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
                    r(i).TapValid <= (others => '0');
                    r(i).ChCnt    <= 0;
                    r(i).DecCnt   <= 0;
                    r(i).OutChCnt <= 0;
                end if;
            end if;
        end process;

    end generate;

    -- Writable coefficients: Stored in the B input registers of the multipliers
    g_coef_writable : if CoefWritable_g generate
        type Coef_r is record
            Data    : CoefData_a(0 to Stages_c - 1);
            We      : std_logic_vector(0 to Stages_c - 1);
            Written : std_logic;
        end record;

        constant CoefInitReg_c : Coef_r := (Data => CoefInit_c(0 to Stages_c - 1), We => (others => '0'), Written => '0');

        type Coef_t is array (natural range <>) of Coef_r;

        function tmrVote (a, b, c : CoefData_a) return CoefData_a is
            variable Result_v : CoefData_a(a'range);
        begin

            for i in a'range loop
                Result_v(i) := tmrVote(a(i), b(i), c(i));
            end loop;

            return Result_v;
        end function;

        function vote (
            Regs   : Coef_t;
            Bypass : std_logic) return Coef_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                Data    => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
                We      => tmrVote(Regs(0).We, Regs(1).We, Regs(2).We),
                Written => tmrVote(Regs(0).Written, Regs(1).Written, Regs(2).Written)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal rw      : Coef_t(0 to RegCopies_c - 1) := (others => CoefInitReg_c);
        signal rw_vote : Coef_t(Tmr_g'range);
        signal rw_next : Coef_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of rw, rw_vote, rw_next : signal is Keep_c;
        attribute preserve of rw : signal is Keep_c;
        attribute dont_merge of rw : signal is Keep_c;
        attribute syn_preserve of rw : signal is KeepInt_c;
        attribute syn_keep of rw_vote, rw_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            rw_vote(copy) <= vote(rw, Bypass(copy));

            p_comb_coef : process (all) is
                variable c, v : Coef_r;
            begin
                c := rw_vote(copy);
                v := c;

                -- Coefficient write
                v.Data := (others => Coef_WrData(copy));
                v.We   := (others => '0');
                if Coef_WrEna(copy) = '1' and Rst(copy) = '0' then
                    v.Written := '1';
                    if fromUslv(Coef_Addr(copy)) < Stages_c then
                        v.We(fromUslv(Coef_Addr(copy))) := '1';
                    end if;
                end if;

                -- Reset loads the initial values unless coefficients were written at runtime
                if Rst(copy) = '1' and c.Written = '0' then
                    v.Data := CoefInit_c(0 to Stages_c - 1);
                    v.We   := (others => '1');
                end if;

                rw_next(copy) <= v;
            end process;

            CoefData(copy) <= rw_vote(copy).Data;
            CoefWe(copy)   <= rw_vote(copy).We;

        end generate;

        g_reg_coef : for i in rw'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq_coef : process (Clk) is
            begin
                if rising_edge(Clk) then
                    rw(i) <= rw_next(Src_c);
                end if;
            end process;

        end generate;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Delay Lines
    -----------------------------------------------------------------------------------------------
    -- Symmetric: All taps read from one folded delay line that runs in the timing of the input
    g_delay_line : if IsSymmetric_g generate

        g_copy : for copy in Tmr_g'range generate

            DelayLine(copy)(0) <= In_Data(copy);

        end generate;

        g_sample : for i in 1 to Taps_g - 1 generate
            signal DelIn  : tmr_slv_t(Tmr_g'range)(cl_fix_width(InFmt_c) - 1 downto 0);
            signal DelOut : tmr_slv_t(Tmr_g'range)(cl_fix_width(InFmt_c) - 1 downto 0);
        begin

            g_copy : for copy in Tmr_g'range generate

                DelIn(copy)        <= DelayLine(copy)(i - 1);
                DelayLine(copy)(i) <= DelOut(copy);

            end generate;

            i_delay : entity work.osh_base_delay_core
                generic map (
                    Width_g       => InWidth_c,
                    Delay_g       => Channels_g,
                    RstState_g    => true,
                    RamBehavior_g => DataRamBehavior_g,
                    RamStyle_g    => DataMemStyle_g,
                    Tmr_g         => Tmr_g,
                    RamTmr_g      => RamTmr_g
                )
                port map (
                    Clk      => Clk,
                    Rst      => Rst,
                    In_Data  => DelIn,
                    In_Valid => In_Valid,
                    Out_Data => DelOut
                );

        end generate;

    end generate;

    g_tap : for i in 0 to Stages_c - 1 generate
        signal TapA : tmr_slv_t(Tmr_g'range)(cl_fix_width(InFmt_c) - 1 downto 0);
        signal TapC : tmr_slv_t(Tmr_g'range)(cl_fix_width(InFmt_c) - 1 downto 0);
    begin

        -- Symmetric: Stage i is i clock cycles late because of the adder chain, the samples must be too.
        -- Free-running without reset: After a reset, the first sample only sees the cleared delay line.
        g_sym : if tapRequiresMult(i) and IsSymmetric_g generate
            signal LineA : tmr_slv_t(Tmr_g'range)(cl_fix_width(InFmt_c) - 1 downto 0);
            signal LineC : tmr_slv_t(Tmr_g'range)(cl_fix_width(InFmt_c) - 1 downto 0);
        begin

            g_copy : for copy in Tmr_g'range generate

                LineA(copy) <= DelayLine(copy)(i);
                LineC(copy) <= DelayLine(copy)(Taps_g - 1 - i);

            end generate;

            i_align_a : entity work.osh_base_delay_core
                generic map (
                    Width_g       => InWidth_c,
                    Delay_g       => i,
                    RstState_g    => false,
                    RamBehavior_g => DataRamBehavior_g,
                    RamStyle_g    => DataMemStyle_g,
                    Tmr_g         => Tmr_g,
                    RamTmr_g      => RamTmr_g
                )
                port map (
                    Clk      => Clk,
                    Rst      => Rst,
                    In_Data  => LineA,
                    Out_Data => TapA
                );

            i_align_c : entity work.osh_base_delay_core
                generic map (
                    Width_g       => InWidth_c,
                    Delay_g       => i,
                    RstState_g    => false,
                    RamBehavior_g => DataRamBehavior_g,
                    RamStyle_g    => DataMemStyle_g,
                    Tmr_g         => Tmr_g,
                    RamTmr_g      => RamTmr_g
                )
                port map (
                    Clk      => Clk,
                    Rst      => Rst,
                    In_Data  => LineC,
                    Out_Data => TapC
                );

        end generate;

        g_multi : if i > 0 and not IsSymmetric_g and Channels_g > 1 generate
            signal DelIn  : tmr_slv_t(Tmr_g'range)(cl_fix_width(InFmt_c) - 1 downto 0);
            signal DelVld : tmr_sl_t(Tmr_g'range);
        begin

            g_copy : for copy in Tmr_g'range generate

                DelIn(copy)  <= PipeACasc(copy)(i * InWidth_c - 1 downto (i - 1) * InWidth_c);
                DelVld(copy) <= TapValid(copy)(i);
                TapC(copy)   <= (others => '0');

            end generate;

            i_delay : entity work.osh_base_delay_core
                generic map (
                    Width_g       => InWidth_c,
                    Delay_g       => Channels_g - 1,
                    RstState_g    => true,
                    RamBehavior_g => DataRamBehavior_g,
                    RamStyle_g    => DataMemStyle_g,
                    Tmr_g         => Tmr_g,
                    RamTmr_g      => RamTmr_g
                )
                port map (
                    Clk      => Clk,
                    Rst      => Rst,
                    In_Data  => DelIn,
                    In_Valid => DelVld,
                    Out_Data => TapA
                );

        end generate;

        g_copy : for copy in Tmr_g'range generate

            g_sym_zero : if IsSymmetric_g and not tapRequiresMult(i) generate
                TapA(copy) <= (others => '0');
                TapC(copy) <= (others => '0');
            end generate;

            -- Not symmetric: The samples run through the A cascade. A sample of the same channel is Channels_g samples
            -- old and the A cascade already provides one sample of delay.
            g_first : if i = 0 and not IsSymmetric_g generate
                TapA(copy) <= In_Data(copy);
                TapC(copy) <= (others => '0');
            end generate;

            g_single : if i > 0 and not IsSymmetric_g and Channels_g = 1 generate
                TapA(copy) <= (others => '0');
                TapC(copy) <= (others => '0');
            end generate;

            PipeValid(copy)(i)                                               <= TapValid(copy)(i);
            PipeA(copy)((i + 1) * InWidth_c - 1 downto i * InWidth_c)        <= TapA(copy);
            PipeC(copy)((i + 1) * InWidth_c - 1 downto i * InWidth_c)        <= TapC(copy);
            PipeCoefWe(copy)(i)                                              <= CoefWe(copy)(i);
            PipeCoef(copy)((i + 1) * CoefWidth_c - 1 downto i * CoefWidth_c) <= CoefData(copy)(i);

        end generate;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- MACC Chain and Output Resize
    -----------------------------------------------------------------------------------------------
    i_macc : entity work.osh_fix_private_fir_par_core
        generic map (
            InFmt_g        => InFmt_g,
            CoefFmt_g      => CoefFmt_g,
            AccuFmt_g      => to_string(AccuFmt_c),
            OutFmt_g       => OutFmt_g,
            Channels_g     => Channels_g,
            Taps_g         => Taps_g,
            Stages_g       => Stages_c,
            IsSymmetric_g  => IsSymmetric_g,
            Round_g        => Round_g,
            Saturate_g     => Saturate_g,
            MultRegs_g     => MultRegs_g,
            CoefInit_g     => CoefInit_g,
            CoefWritable_g => CoefWritable_g,
            Tmr_g          => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            In_TapValid    => PipeValid,
            In_TapA        => PipeA,
            In_TapC        => PipeC,
            In_CoefWe      => PipeCoefWe,
            In_Coef        => PipeCoef,
            Dec_Ena        => DecEna,
            Out_ACasc      => PipeACasc,
            Out_ChainValid => ChainValid,
            Out_Valid      => PipeOut_Vld,
            Out_Data       => Out_Data
        );

end architecture;
