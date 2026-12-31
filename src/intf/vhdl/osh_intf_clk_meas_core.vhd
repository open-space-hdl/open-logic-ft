---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity measures the frequency of a clock under the assumption that
-- the frequency of the main-clock (Clk) is exactly correct.
--
-- Documentation: doc/intf/osh_intf_clk_meas.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_intf_clk_meas of Open Logic.
-- Wrappers:
--   osh_intf_clk_meas                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_intf_clk_meas_dtmr           ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_intf_clk_meas_core is
    generic (
        ClkFrequency_g        : real;
        MaxClkTestFrequency_g : real                  := 1.0e9;
        SyncStages_g          : positive range 2 to 4 := 2;
        Tmr_g                 : tmr_mode_t            := TmrNone_c
    );
    port (
        -- Control Signals
        Clk        : in    std_logic;
        Rst        : in    tmr_sl_t(Tmr_g'range);
        -- Test Results
        ClkTest    : in    std_logic;
        Freq_Hz    : out   tmr_slv_t(Tmr_g'range)(31 downto 0);
        Freq_Valid : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_intf_clk_meas_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c             : string  := "osh_intf_clk_meas";
    constant MaxClkTestFrequencyInt_c : integer := integer(MaxClkTestFrequency_g);
    constant ResultWidth_c            : integer := log2ceil(integer(MaxClkTestFrequencyInt_c)+1);

    -- *** Two Process Method ***
    -- The registers of the two clock domains are kept in separate records
    type TwoProcess_r is record
        AwaitResult : std_logic;
        Freq_Hz     : std_logic_vector(31 downto 0);
        Freq_Valid  : std_logic;
    end record;

    type TwoProcessTest_r is record
        Cntr        : integer range 0 to MaxClkTestFrequencyInt_c;
        Result      : std_logic_vector(ResultWidth_c-1 downto 0);
        ResultValid : std_logic;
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
            AwaitResult => tmrVote(Regs(0).AwaitResult, Regs(1).AwaitResult, Regs(2).AwaitResult),
            Freq_Hz     => tmrVote(Regs(0).Freq_Hz, Regs(1).Freq_Hz, Regs(2).Freq_Hz),
            Freq_Valid  => tmrVote(Regs(0).Freq_Valid, Regs(1).Freq_Valid, Regs(2).Freq_Valid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    type TwoProcessTest_t is array (natural range <>) of TwoProcessTest_r;

    function vote (
        Regs   : TwoProcessTest_t;
        Bypass : std_logic) return TwoProcessTest_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Cntr        => tmrVote(Regs(0).Cntr, Regs(1).Cntr, Regs(2).Cntr),
            Result      => tmrVote(Regs(0).Result, Regs(1).Result, Regs(2).Result),
            ResultValid => tmrVote(Regs(0).ResultValid, Regs(1).ResultValid, Regs(2).ResultValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal rt      : TwoProcessTest_t(0 to RegCopies_c - 1);
    signal rt_vote : TwoProcessTest_t(Tmr_g'range);
    signal rt_next : TwoProcessTest_t(Tmr_g'range);

    -- Signals in the clock domain Clk
    signal SecPulse    : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal SecTick     : tmr_sl_t(Tmr_g'range);
    signal ResultValid : tmr_sl_t(Tmr_g'range);
    signal Result      : tmr_slv_t(Tmr_g'range)(ResultWidth_c-1 downto 0);

    -- Signals in the clock domain ClkTest
    signal RstTest         : tmr_sl_t(Tmr_g'range);
    signal SecPulseTest    : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal ResultTest      : tmr_slv_t(Tmr_g'range)(ResultWidth_c-1 downto 0);
    signal ResultValidTest : tmr_sl_t(Tmr_g'range);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next    : signal is Keep_c;
    attribute dont_touch of rt, rt_vote, rt_next : signal is Keep_c;
    attribute preserve of r                      : signal is Keep_c;
    attribute preserve of rt                     : signal is Keep_c;
    attribute dont_merge of r                    : signal is Keep_c;
    attribute dont_merge of rt                   : signal is Keep_c;
    attribute syn_preserve of r                  : signal is KeepInt_c;
    attribute syn_preserve of rt                 : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next         : signal is KeepInt_c;
    attribute syn_keep of rt_vote, rt_next       : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_intf_clk_meas_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert ClkFrequency_g >= 100.0
        report errorMessage(EntityName_c, "ClkFrequency_g must >= 100 Hz")
        severity failure;

    assert MaxClkTestFrequency_g >= 100.0
        report errorMessage(EntityName_c, "MaxClkTestFrequency_g must be >= 100 Hz")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy)  <= vote(r, Bypass(copy));
        rt_vote(copy) <= vote(rt, Bypass(copy));

        -- *** Control Logic ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            v.Freq_Valid := '0';

            -- A new pulse requests a new result
            if SecTick(copy) = '1' then
                v.AwaitResult := '1';
                -- If the previous request was not answered, the test clock is not running
                if c.AwaitResult = '1' then
                    v.Freq_Hz    := (others => '0');
                    v.Freq_Valid := '1';
                end if;
            end if;

            -- Result received
            if ResultValid(copy) = '1' then
                v.Freq_Hz     := std_logic_vector(resize(unsigned(Result(copy)), Freq_Hz(copy)'length));
                v.AwaitResult := '0';
                v.Freq_Valid  := '1';
            end if;

            r_next(copy) <= v;
        end process;

        Freq_Hz(copy)    <= r_vote(copy).Freq_Hz;
        Freq_Valid(copy) <= r_vote(copy).Freq_Valid;

        -- *** Measurement Logic ***
        p_comb_test : process (all) is
            variable c, v : TwoProcessTest_r;
        begin
            c := rt_vote(copy);
            v := c;

            v.ResultValid := '0';
            if SecPulseTest(copy)(0) = '1' then
                v.Result      := toUslv(c.Cntr, ResultWidth_c);
                v.Cntr        := 1; -- the first edge implicitly arrived
                v.ResultValid := '1';
            elsif c.Cntr /= MaxClkTestFrequencyInt_c then
                v.Cntr := c.Cntr + 1;
            end if;

            rt_next(copy) <= v;
        end process;

        ResultTest(copy)      <= rt_vote(copy).Result;
        ResultValidTest(copy) <= rt_vote(copy).ResultValid;

        SecPulse(copy)(0) <= SecTick(copy);

    end generate;

    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).AwaitResult <= '0';
                    r(i).Freq_Hz     <= (others => '0');
                    r(i).Freq_Valid  <= '0';
                end if;
            end if;
        end process;

    end generate;

    g_reg_test : for i in rt'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_test : process (ClkTest) is
        begin
            if rising_edge(ClkTest) then
                rt(i) <= rt_next(Src_c);
                if RstTest(Src_c) = '1' then
                    rt(i).Cntr        <= 0;
                    rt(i).ResultValid <= '0';
                end if;
            end if;
        end process;

    end generate;

    -- *** Generate second pulse ***
    i_sec_pulse : entity work.osh_base_strobe_gen_core
        generic map (
            FreqClkHz_g    => ClkFrequency_g,
            FreqStrobeHz_g => 1.0,
            Tmr_g          => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            Out_Valid => SecTick
        );

    -- *** Clock Crossings ***
    i_sec_pulse_cc : entity work.osh_base_cc_pulse_core
        generic map (
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk     => Clk,
            In_RstIn   => Rst,
            In_Pulse   => SecPulse,
            Out_Clk    => ClkTest,
            Out_RstOut => RstTest,
            Out_Pulse  => SecPulseTest
        );

    i_result_cc : entity work.osh_base_cc_simple_core
        generic map (
            Width_g      => ResultWidth_c,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk    => ClkTest,
            In_Data   => ResultTest,
            In_Valid  => ResultValidTest,
            Out_Clk   => Clk,
            Out_RstIn => Rst,
            Out_Data  => Result,
            Out_Valid => ResultValid
        );

end architecture;
