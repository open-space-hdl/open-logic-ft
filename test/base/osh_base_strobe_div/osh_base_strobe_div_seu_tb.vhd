---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of osh_base_strobe_div. A copy of the registers is upset by
-- forcing its reset through a VHDL-2008 external name for one clock cycle.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

library osh;
    use osh.osh_base_pkg_math.all;
    use osh.osh_base_pkg_logic.all;
    use osh.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity osh_base_strobe_div_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean := false;
        Latency_g    : natural := 1
    );
end entity;

architecture sim of osh_base_strobe_div_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant FreqClkHz_c  : real    := 100.0e6;
    constant MaxRatio_c   : natural := 16;
    constant PeriodClks_c : natural := 10; -- Ratio of the test, with an input strobe in every clock cycle
    constant ClkPeriod_c  : time    := (1 sec) / FreqClkHz_c;

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk       : std_logic                                           := '0';
    signal Rst       : std_logic                                           := '1';
    signal In_Ratio  : std_logic_vector(log2ceil(MaxRatio_c) - 1 downto 0) := toUslv(PeriodClks_c - 1, log2ceil(MaxRatio_c));
    signal In_Valid  : std_logic                                           := '1';
    signal Out_Valid : std_logic;

    -- Ports of the DUT, one element per copy
    signal Out_ValidTmr : tmr_sl_t(0 to 2);
    signal RstTmr       : tmr_sl_t(0 to 2);

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                  := 0;
    signal UpsetCopies : std_logic_vector(0 to 2) := "000";
    signal UpsetRst    : std_logic_vector(0 to 2) := "000";
    signal Strobes     : natural                  := 0;
    signal WrongPeriod : natural                  := 0;

    -----------------------------------------------------------------------------------------------
    -- Procedures
    -----------------------------------------------------------------------------------------------
    -- Copy mask with only copy c selected
    function oneCopy (c : natural) return std_logic_vector is
        variable Mask_v : std_logic_vector(0 to 2) := "000";
    begin
        Mask_v(c) := '1';
        return Mask_v;
    end function;

begin

    -----------------------------------------------------------------------------------------------
    -- DUT
    -----------------------------------------------------------------------------------------------
    i_dut : entity osh.osh_base_strobe_div_core
        generic map (
            MaxRatio_g   => MaxRatio_c,
            Latency_g    => Latency_g,
            AsyncReset_g => AsyncReset_g,
            Tmr_g        => TmrDistributed_c
        )
        port map (
            Clk       => Clk,
            Rst       => RstTmr,
            In_Ratio  => (0 to 2 => In_Ratio),
            In_Valid  => (0 to 2 => In_Valid),
            Out_Valid => Out_ValidTmr
        );

    -- Majority of the copies
    Out_Valid <= tmrVote(Out_ValidTmr);

    -----------------------------------------------------------------------------------------------
    -- Clock
    -----------------------------------------------------------------------------------------------
    Clk <= not Clk after 0.5 * ClkPeriod_c;

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 100 us);

    p_control : process is
        variable Wrong_v   : natural;
        variable Strobes_v : natural;
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until falling_edge(Clk);
            Rst <= '1';
            wait for 5 * ClkPeriod_c;
            wait until falling_edge(Clk);
            Rst <= '0';
            wait for 3 * PeriodClks_c * ClkPeriod_c;

            -- An upset of one copy at a time is masked: every strobe period stays exact
            if run("Upset-Single") then
                Wrong_v   := WrongPeriod;
                Strobes_v := Strobes;

                -- Upsets at every phase of the counter
                for i in 0 to 29 loop
                    UpsetCopies <= oneCopy(i mod 3);
                    UpsetReq    <= UpsetReq + 1;
                    wait for (PeriodClks_c + 1) * ClkPeriod_c;
                end loop;

                wait for 2 * PeriodClks_c * ClkPeriod_c;
                check_equal(WrongPeriod, Wrong_v, "Strobe period changed by an upset of one copy");
                check(Strobes - Strobes_v >= 30, "Strobes missing");

            -- An upset of two copies at the same time is visible: the counter restarts and a period is longer (proves
            -- that the injection reaches every copy)
            elsif run("Upset-Double") then

                for c in 0 to 2 loop
                    Wrong_v     := WrongPeriod;
                    wait until falling_edge(Clk) and Out_Valid = '1';
                    wait for 4 * ClkPeriod_c;
                    UpsetCopies <= not oneCopy(c);
                    UpsetReq    <= UpsetReq + 1;
                    wait for 3 * PeriodClks_c * ClkPeriod_c;
                    check(WrongPeriod > Wrong_v, "Strobe period not changed by an upset of all copies but " & integer'image(c));
                end loop;

            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Strobe period monitor (in clock cycles)
    -----------------------------------------------------------------------------------------------
    p_monitor : process (Clk) is
        variable Cycles_v : natural := 0;
        variable Ref_v    : boolean := false;
    begin
        if rising_edge(Clk) then
            Cycles_v := Cycles_v + 1;
            if Rst = '1' then
                Cycles_v := 0;
                Ref_v    := false;
            elsif Out_Valid = '1' then
                -- The first strobe after reset has no reference
                if Cycles_v /= PeriodClks_c and Ref_v then
                    WrongPeriod <= WrongPeriod + 1;
                end if;
                Strobes  <= Strobes + 1;
                Cycles_v := 0;
                Ref_v    := true;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------------------------------
    -- Upset injection: the registers of the selected copies are reset for one clock cycle
    -----------------------------------------------------------------------------------------------
    g_upset : for c in 0 to 2 generate

        p_upset : process is
        begin
            wait on UpsetReq;
            if UpsetCopies(c) = '1' then
                wait until rising_edge(Clk);
                wait for 0.25 * ClkPeriod_c;
                UpsetRst(c) <= '1';
                wait until rising_edge(Clk);
                wait for 0.25 * ClkPeriod_c;
                UpsetRst(c) <= '0';
            end if;
        end process;

        RstTmr(c) <= Rst or UpsetRst(c);

    end generate;

end architecture;
