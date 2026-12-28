---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of the output registers of osh_base_arb_prio. A copy of the
-- registers is upset by forcing its reset through a VHDL-2008 external name for one clock cycle.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

library olo;
    use olo.osh_base_pkg_math.all;
    use olo.osh_base_pkg_logic.all;
    use olo.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity osh_base_arb_prio_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean  := false;
        Latency_g    : positive := 2
    );
end entity;

architecture sim of osh_base_arb_prio_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant Width_c     : natural := 5;
    constant ClkPeriod_c : time    := 10 ns;

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk       : std_logic                              := '0';
    signal Rst       : std_logic                              := '1';
    signal In_Req    : std_logic_vector(Width_c - 1 downto 0) := (others => '0');
    signal Out_Grant : std_logic_vector(Width_c - 1 downto 0);

    -- Ports of the DUT, one element per copy
    signal Out_GrantTmr : tmr_slv_t(0 to 2)(Width_c - 1 downto 0);
    signal RstTmr       : tmr_sl_t(0 to 2);

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                  := 0;
    signal UpsetCopies : std_logic_vector(0 to 2) := "000";
    signal UpsetRst    : std_logic_vector(0 to 2) := "000";
    signal CheckGrant  : boolean                  := false;
    signal Mismatches  : natural                  := 0;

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
    i_dut : entity olo.osh_base_arb_prio_core
        generic map (
            Width_g      => Width_c,
            Latency_g    => Latency_g,
            AsyncReset_g => AsyncReset_g,
            Tmr_g        => TmrDistributed_c
        )
        port map (
            Clk       => Clk,
            Rst       => RstTmr,
            In_Req    => (0 to 2 => In_Req),
            Out_Grant => Out_GrantTmr
        );

    -- Majority of the copies
    Out_Grant <= tmrVote(Out_GrantTmr);

    -----------------------------------------------------------------------------------------------
    -- Clock
    -----------------------------------------------------------------------------------------------
    Clk <= not Clk after 0.5 * ClkPeriod_c;

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 100 us);

    p_control : process is
        variable Count_v : natural;
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until falling_edge(Clk);
            In_Req     <= (others => '0');
            CheckGrant <= false;
            Rst        <= '1';
            wait for 5 * ClkPeriod_c;
            wait until falling_edge(Clk);
            Rst        <= '0';

            -- Requests of inputs 1 and 2: the grant of input 2 is at the output after the latency
            In_Req <= "00110";
            wait for (Latency_g + 2) * ClkPeriod_c;
            wait until falling_edge(Clk);
            check_equal(Out_Grant, 2#00100#, "Out_Grant before upsets");

            -- An upset of one copy at a time is masked: the grant stays
            if run("Upset-Single") then
                Count_v    := Mismatches;
                CheckGrant <= true;

                for c in 0 to 2 loop
                    UpsetCopies <= oneCopy(c);
                    UpsetReq    <= UpsetReq + 1;
                    wait for 5 * ClkPeriod_c;
                end loop;

                CheckGrant <= false;
                check_equal(Mismatches, Count_v, "Grant changed by an upset of one copy");

            -- An upset of two copies at the same time is visible: the grant is lost for a clock cycle (proves that the
            -- injection reaches every copy)
            elsif run("Upset-Double") then
                CheckGrant <= true;

                for c in 0 to 2 loop
                    Count_v     := Mismatches;
                    UpsetCopies <= not oneCopy(c);
                    UpsetReq    <= UpsetReq + 1;
                    wait for 5 * ClkPeriod_c;
                    check(Mismatches > Count_v, "Grant not changed by an upset of all copies but " & integer'image(c));
                    wait until falling_edge(Clk);
                    check_equal(Out_Grant, 2#00100#, "Out_Grant after upsets of all copies but " & integer'image(c));
                end loop;

                CheckGrant <= false;
            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Grant monitor
    -----------------------------------------------------------------------------------------------
    p_monitor : process (Clk) is
    begin
        if falling_edge(Clk) then
            if CheckGrant and Out_Grant /= "00100" then
                Mismatches <= Mismatches + 1;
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
