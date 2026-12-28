---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of the read valid pipeline of osh_base_ram_sp. A copy of the
-- pipeline is upset by forcing its reset through a VHDL-2008 external name for one clock cycle.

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
entity osh_base_ram_sp_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean               := false;
        RdLatency_g  : positive range 1 to 2 := 2
    );
end entity;

architecture sim of osh_base_ram_sp_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant Width_c     : positive := 16;
    constant ClkPeriod_c : time     := 10 ns;

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk     : std_logic                              := '0';
    signal Rst     : std_logic                              := '1';
    signal Addr    : std_logic_vector(3 downto 0)           := (others => '0');
    signal WrEna   : std_logic                              := '0';
    signal WrData  : std_logic_vector(Width_c - 1 downto 0) := (others => '0');
    signal RdEna   : std_logic                              := '0';
    signal RdData  : std_logic_vector(Width_c - 1 downto 0);
    signal RdValid : std_logic;

    -- Ports of the DUT, one element per copy
    signal RdDataTmr  : tmr_slv_t(0 to 2)(Width_c - 1 downto 0);
    signal RdValidTmr : tmr_sl_t(0 to 2);
    signal RstTmr     : tmr_sl_t(0 to 2);

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                            := 0;
    signal UpsetCopies : std_logic_vector(0 to 2)           := "000";
    signal UpsetRst    : std_logic_vector(0 to 2)           := "000";
    signal ExpValid    : std_logic_vector(1 to RdLatency_g) := (others => '0');
    signal CheckValid  : boolean                            := false;
    signal Mismatches  : natural                            := 0;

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
    i_dut : entity osh.osh_base_ram_sp_core
        generic map (
            Depth_g      => 16,
            Width_g      => Width_c,
            RdLatency_g  => RdLatency_g,
            AsyncReset_g => AsyncReset_g,
            Tmr_g        => TmrDistributed_c
        )
        port map (
            Clk     => Clk,
            Rst     => RstTmr,
            Addr    => (0 to 2 => Addr),
            WrEna   => (0 to 2 => WrEna),
            WrData  => (0 to 2 => WrData),
            RdEna   => (0 to 2 => RdEna),
            RdData  => RdDataTmr,
            RdValid => RdValidTmr
        );

    -- Majority of the copies
    RdData  <= tmrVote(RdDataTmr);
    RdValid <= tmrVote(RdValidTmr);

    -----------------------------------------------------------------------------------------------
    -- Clock
    -----------------------------------------------------------------------------------------------
    Clk <= not Clk after 0.5 * ClkPeriod_c;

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 100 us);

    p_control : process is
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until falling_edge(Clk);
            RdEna      <= '0';
            CheckValid <= false;
            Rst        <= '1';
            wait for 5 * ClkPeriod_c;
            wait until falling_edge(Clk);
            Rst        <= '0';
            wait for 5 * ClkPeriod_c;
            wait until falling_edge(Clk);

            -- An upset of one copy at a time is masked: RdValid follows RdEna
            if run("Upset-Single") then
                CheckValid <= true;

                for i in 0 to 59 loop
                    -- Read pattern with gaps
                    if i mod 7 = 3 then
                        RdEna <= '0';
                    else
                        RdEna <= '1';
                    end if;
                    if i mod 15 = 5 then
                        UpsetCopies <= oneCopy((i / 15) mod 3);
                        UpsetReq    <= UpsetReq + 1;
                    end if;
                    wait until falling_edge(Clk);
                end loop;

                RdEna      <= '0';
                wait for 5 * ClkPeriod_c;
                CheckValid <= false;
                check_equal(Mismatches, 0, "RdValid did not follow RdEna");

            -- An upset of two copies at the same time is visible (proves that the injection reaches every copy)
            elsif run("Upset-Double") then
                RdEna <= '1';
                wait for 5 * ClkPeriod_c;

                for c in 0 to 2 loop
                    wait until falling_edge(Clk);
                    check_equal(RdValid, '1', "RdValid before upset");
                    UpsetCopies <= not oneCopy(c);
                    UpsetReq    <= UpsetReq + 1;
                    wait until rising_edge(Clk);
                    wait until rising_edge(Clk);
                    wait until falling_edge(Clk);
                    check_equal(RdValid, '0', "RdValid after upset of all copies but " & integer'image(c));
                    wait for 5 * ClkPeriod_c;
                end loop;

                RdEna <= '0';
            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Expected RdValid: RdEna delayed by the read latency
    -----------------------------------------------------------------------------------------------
    p_expected : process (Clk) is
    begin
        if rising_edge(Clk) then
            ExpValid(1) <= RdEna;
            if RdLatency_g > 1 then
                ExpValid(2 to RdLatency_g) <= ExpValid(1 to RdLatency_g - 1);
            end if;
        end if;
        if falling_edge(Clk) then
            if CheckValid and RdValid /= ExpValid(RdLatency_g) then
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
