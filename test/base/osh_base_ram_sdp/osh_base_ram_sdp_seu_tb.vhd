---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of the read valid pipeline of osh_base_ram_sdp, with the
-- read side on Clk or on Rd_Clk. A copy of the pipeline is upset by forcing its reset through a
-- VHDL-2008 external name for one clock cycle.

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
entity osh_base_ram_sdp_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean := false;
        IsAsync_g    : boolean := false
    );
end entity;

architecture sim of osh_base_ram_sdp_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant Width_c       : positive := 16;
    constant RdLatency_c   : positive := 2;
    constant ClkPeriod_c   : time     := 10 ns;
    constant RdClkPeriod_c : time     := 23 ns;

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk      : std_logic := '0';
    signal Rst      : std_logic := '1';
    signal Rd_Clk   : std_logic := '0';
    signal Rd_Rst   : std_logic := '1';
    signal Rd_Ena   : std_logic := '0';
    signal Rd_Data  : std_logic_vector(Width_c - 1 downto 0);
    signal Rd_Valid : std_logic;

    -- Clock and reset of the read side
    signal RdSideClk : std_logic;
    signal RdSideRst : std_logic;

    -- Ports of the DUT, one element per copy
    signal Rd_DataTmr  : tmr_slv_t(0 to 2)(Width_c - 1 downto 0);
    signal Rd_ValidTmr : tmr_sl_t(0 to 2);
    signal RstTmr      : tmr_sl_t(0 to 2);
    signal Rd_RstTmr   : tmr_sl_t(0 to 2);

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                            := 0;
    signal UpsetCopies : std_logic_vector(0 to 2)           := "000";
    signal UpsetRst    : std_logic_vector(0 to 2)           := "000";
    signal ExpValid    : std_logic_vector(1 to RdLatency_c) := (others => '0');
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
    i_dut : entity olo.osh_base_ram_sdp_core
        generic map (
            Depth_g      => 16,
            Width_g      => Width_c,
            IsAsync_g    => IsAsync_g,
            RdLatency_g  => RdLatency_c,
            AsyncReset_g => AsyncReset_g,
            Tmr_g        => TmrDistributed_c
        )
        port map (
            Clk      => Clk,
            Rst      => RstTmr,
            Wr_Addr  => (others => (others => '0')),
            Wr_Ena   => (0 to 2 => '0'),
            Wr_Data  => (others => (others => '0')),
            Rd_Clk   => Rd_Clk,
            Rd_Rst   => Rd_RstTmr,
            Rd_Addr  => (others => (others => '0')),
            Rd_Ena   => (0 to 2 => Rd_Ena),
            Rd_Data  => Rd_DataTmr,
            Rd_Valid => Rd_ValidTmr
        );

    -- Majority of the copies
    Rd_Data  <= tmrVote(Rd_DataTmr);
    Rd_Valid <= tmrVote(Rd_ValidTmr);

    -----------------------------------------------------------------------------------------------
    -- Clocks
    -----------------------------------------------------------------------------------------------
    Clk    <= not Clk after 0.5 * ClkPeriod_c;
    Rd_Clk <= not Rd_Clk after 0.5 * RdClkPeriod_c;

    RdSideClk <= Rd_Clk when IsAsync_g else Clk;
    RdSideRst <= Rd_Rst when IsAsync_g else Rst;

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 100 us);

    p_control : process is
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until falling_edge(RdSideClk);
            Rd_Ena     <= '0';
            CheckValid <= false;
            Rst        <= '1';
            Rd_Rst     <= '1';
            wait for 5 * RdClkPeriod_c;
            wait until falling_edge(RdSideClk);
            Rst        <= '0';
            Rd_Rst     <= '0';
            wait for 5 * RdClkPeriod_c;
            wait until falling_edge(RdSideClk);

            -- An upset of one copy at a time is masked: Rd_Valid follows Rd_Ena
            if run("Upset-Single") then
                CheckValid <= true;

                for i in 0 to 59 loop
                    -- Read pattern with gaps
                    if i mod 7 = 3 then
                        Rd_Ena <= '0';
                    else
                        Rd_Ena <= '1';
                    end if;
                    if i mod 15 = 5 then
                        UpsetCopies <= oneCopy((i / 15) mod 3);
                        UpsetReq    <= UpsetReq + 1;
                    end if;
                    wait until falling_edge(RdSideClk);
                end loop;

                Rd_Ena     <= '0';
                wait for 5 * RdClkPeriod_c;
                CheckValid <= false;
                check_equal(Mismatches, 0, "Rd_Valid did not follow Rd_Ena");

            -- An upset of two copies at the same time is visible (proves that the injection reaches every copy)
            elsif run("Upset-Double") then
                Rd_Ena <= '1';
                wait for 5 * RdClkPeriod_c;

                for c in 0 to 2 loop
                    wait until falling_edge(RdSideClk);
                    check_equal(Rd_Valid, '1', "Rd_Valid before upset");
                    UpsetCopies <= not oneCopy(c);
                    UpsetReq    <= UpsetReq + 1;
                    wait until rising_edge(RdSideClk);
                    wait until rising_edge(RdSideClk);
                    wait until falling_edge(RdSideClk);
                    check_equal(Rd_Valid, '0', "Rd_Valid after upset of all copies but " & integer'image(c));
                    wait for 5 * RdClkPeriod_c;
                end loop;

                Rd_Ena <= '0';
            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Expected Rd_Valid: Rd_Ena delayed by the read latency
    -----------------------------------------------------------------------------------------------
    p_expected : process (RdSideClk) is
    begin
        if rising_edge(RdSideClk) then
            ExpValid <= Rd_Ena & ExpValid(1 to RdLatency_c - 1);
        end if;
        if falling_edge(RdSideClk) then
            if CheckValid and Rd_Valid /= ExpValid(RdLatency_c) then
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
                wait until rising_edge(RdSideClk);
                wait for 0.25 * ClkPeriod_c;
                UpsetRst(c) <= '1';
                wait until rising_edge(RdSideClk);
                wait for 0.25 * ClkPeriod_c;
                UpsetRst(c) <= '0';
            end if;
        end process;

        RstTmr(c)    <= Rst or UpsetRst(c);
        Rd_RstTmr(c) <= Rd_Rst or UpsetRst(c);

    end generate;

end architecture;
