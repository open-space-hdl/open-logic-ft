---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of osh_ft_ecc_monitor. A copy of the registers is upset by
-- forcing its reset through a VHDL-2008 external name for one clock cycle.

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
entity osh_ft_ecc_monitor_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean := false
    );
end entity;

architecture sim of osh_ft_ecc_monitor_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant Channels_c     : positive := 2;
    constant CounterWidth_c : positive := 8;
    constant ClkPeriod_c    : time     := 10 ns;

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk        : std_logic                                 := '0';
    signal Rst        : std_logic                                 := '1';
    signal In_EccSec  : std_logic_vector(Channels_c - 1 downto 0) := (others => '0');
    signal In_EccDed  : std_logic_vector(Channels_c - 1 downto 0) := (others => '0');
    signal DedSticky  : std_logic_vector(Channels_c - 1 downto 0);
    signal Rd_Channel : std_logic_vector(0 downto 0)              := (others => '0');
    signal Rd_Ena     : std_logic                                 := '0';
    signal Rd_SecCnt  : std_logic_vector(CounterWidth_c - 1 downto 0);
    signal Rd_DedCnt  : std_logic_vector(CounterWidth_c - 1 downto 0);
    signal Rd_Valid   : std_logic;

    -- Ports of the DUT, one element per copy
    signal DedStickyTmr : tmr_slv_t(0 to 2)(Channels_c - 1 downto 0);
    signal Rd_SecCntTmr : tmr_slv_t(0 to 2)(CounterWidth_c - 1 downto 0);
    signal Rd_DedCntTmr : tmr_slv_t(0 to 2)(CounterWidth_c - 1 downto 0);
    signal Rd_ValidTmr  : tmr_sl_t(0 to 2);
    signal RstTmr       : tmr_sl_t(0 to 2);

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                  := 0;
    signal UpsetCopies : std_logic_vector(0 to 2) := "000";
    signal UpsetRst    : std_logic_vector(0 to 2) := "000";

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

    -- Read the counters of a channel and check them
    procedure expectRead (
        Channel           : natural;
        Sec               : natural;
        Ded               : natural;
        Msg               : string;
        signal Rd_Channel : out std_logic_vector;
        signal Rd_Ena     : out std_logic) is
    begin
        wait until falling_edge(Clk);
        Rd_Channel <= toUslv(Channel, 1);
        Rd_Ena     <= '1';
        wait until falling_edge(Clk);
        Rd_Ena     <= '0';
        check_equal(Rd_Valid, '1', "Rd_Valid - " & Msg);
        check_equal(Rd_SecCnt, Sec, "Rd_SecCnt - " & Msg);
        check_equal(Rd_DedCnt, Ded, "Rd_DedCnt - " & Msg);
    end procedure;

begin

    -----------------------------------------------------------------------------------------------
    -- DUT
    -----------------------------------------------------------------------------------------------
    i_dut : entity olo.osh_ft_ecc_monitor_core
        generic map (
            Channels_g     => Channels_c,
            CounterWidth_g => CounterWidth_c,
            AsyncReset_g   => AsyncReset_g,
            Tmr_g          => TmrDistributed_c
        )
        port map (
            Clk        => Clk,
            Rst        => RstTmr,
            In_EccSec  => (0 to 2 => In_EccSec),
            In_EccDed  => (0 to 2 => In_EccDed),
            DedSticky  => DedStickyTmr,
            Rd_Channel => (0 to 2 => Rd_Channel),
            Rd_Ena     => (0 to 2 => Rd_Ena),
            Rd_SecCnt  => Rd_SecCntTmr,
            Rd_DedCnt  => Rd_DedCntTmr,
            Rd_Valid   => Rd_ValidTmr
        );

    -- Majority of the copies
    DedSticky <= tmrVote(DedStickyTmr);
    Rd_SecCnt <= tmrVote(Rd_SecCntTmr);
    Rd_DedCnt <= tmrVote(Rd_DedCntTmr);
    Rd_Valid  <= tmrVote(Rd_ValidTmr);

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
            In_EccSec <= (others => '0');
            In_EccDed <= (others => '0');
            Rst       <= '1';
            wait for 5 * ClkPeriod_c;
            wait until falling_edge(Clk);
            Rst       <= '0';

            -- An upset of one copy at a time is masked: no event is lost and no counter changes
            if run("Upset-Single") then

                -- Events on both channels in every clock cycle, upsets of every copy in between
                for i in 0 to 29 loop
                    In_EccSec <= "01";
                    In_EccDed <= "10";
                    if i mod 5 = 2 then
                        UpsetCopies <= oneCopy((i / 5) mod 3);
                        UpsetReq    <= UpsetReq + 1;
                    end if;
                    wait until falling_edge(Clk);
                end loop;

                In_EccSec <= (others => '0');
                In_EccDed <= (others => '0');
                wait for 5 * ClkPeriod_c;
                check_equal(DedSticky, std_logic_vector'("10"), "DedSticky");
                expectRead(0, 30, 0, "channel 0", Rd_Channel, Rd_Ena);
                expectRead(1, 0, 30, "channel 1", Rd_Channel, Rd_Ena);

            -- An upset of two copies at the same time is visible: the counters are reset (proves that the injection
            -- reaches every copy)
            elsif run("Upset-Double") then

                for c in 0 to 2 loop
                    In_EccSec   <= "01";
                    In_EccDed   <= "10";
                    wait until falling_edge(Clk);
                    In_EccSec   <= (others => '0');
                    In_EccDed   <= (others => '0');
                    wait until falling_edge(Clk);
                    check_equal(DedSticky(1), '1', "DedSticky before upset");
                    UpsetCopies <= not oneCopy(c);
                    UpsetReq    <= UpsetReq + 1;
                    wait for 5 * ClkPeriod_c;
                    check_equal(DedSticky(1), '0', "DedSticky after upset of all copies but " & integer'image(c));
                    expectRead(0, 0, 0, "counters after upset of all copies but " & integer'image(c), Rd_Channel, Rd_Ena);
                end loop;

            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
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
