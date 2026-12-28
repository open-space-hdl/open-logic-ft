---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of osh_ft_fifo_sync (registers of the internal FIFO). A copy
-- of the registers is upset by forcing its reset through a VHDL-2008 external name for one clock
-- cycle.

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
entity osh_ft_fifo_sync_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean := false
    );
end entity;

architecture sim of osh_ft_fifo_sync_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant DataWidth_c : integer := 16;
    constant Depth_c     : integer := 16;
    constant Words_c     : integer := 200;

    -----------------------------------------------------------------------------------------------
    -- TB Defnitions
    -----------------------------------------------------------------------------------------------
    constant ClockFrequency_c : real := 100.0e6;
    constant ClockPeriod_c    : time := (1 sec) / ClockFrequency_c;

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk       : std_logic                                  := '0';
    signal Rst       : std_logic                                  := '1';
    signal In_Data   : std_logic_vector(DataWidth_c - 1 downto 0) := (others => '0');
    signal In_Valid  : std_logic                                  := '0';
    signal In_Ready  : std_logic;
    signal In_Level  : std_logic_vector(log2ceil(Depth_c + 1) - 1 downto 0);
    signal Out_Data  : std_logic_vector(DataWidth_c - 1 downto 0);
    signal Out_Valid : std_logic;
    signal Out_Ready : std_logic                                  := '0';
    signal Out_Level : std_logic_vector(log2ceil(Depth_c + 1) - 1 downto 0);

    -- Ports of the DUT, one element per copy
    signal In_ReadyTmr  : tmr_sl_t(0 to 2);
    signal In_LevelTmr  : tmr_slv_t(0 to 2)(log2ceil(Depth_c + 1) - 1 downto 0);
    signal Out_DataTmr  : tmr_slv_t(0 to 2)(DataWidth_c - 1 downto 0);
    signal Out_ValidTmr : tmr_sl_t(0 to 2);
    signal Out_LevelTmr : tmr_slv_t(0 to 2)(log2ceil(Depth_c + 1) - 1 downto 0);
    signal RstTmr       : tmr_sl_t(0 to 2);

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                  := 0;
    signal UpsetCopies : std_logic_vector(0 to 2) := "000";
    signal UpsetRst    : std_logic_vector(0 to 2) := "000";
    signal RxCount     : natural                  := 0;
    signal Streaming   : boolean                  := false;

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

    -- Upset of the selected copies for one clock cycle (their registers are reset)
    procedure upset (
        Copies             : std_logic_vector(0 to 2);
        signal UpsetCopies : out std_logic_vector(0 to 2);
        signal UpsetReq    : inout natural) is
    begin
        UpsetCopies <= Copies;
        UpsetReq    <= UpsetReq + 1;
        wait for 4 * ClockPeriod_c;
    end procedure;

    -- Write the words First to Last, one word per clock cycle
    procedure writeWords (
        First           : natural;
        Last            : natural;
        signal In_Data  : out std_logic_vector;
        signal In_Valid : out std_logic) is
    begin
        wait until falling_edge(Clk);
        In_Valid <= '1';

        for i in First to Last loop
            In_Data <= toUslv(i, DataWidth_c);
            wait until falling_edge(Clk);
        end loop;

        In_Valid <= '0';
    end procedure;

begin

    -----------------------------------------------------------------------------------------------
    -- DUT
    -----------------------------------------------------------------------------------------------
    i_dut : entity olo.osh_ft_fifo_sync_core
        generic map (
            Width_g      => DataWidth_c,
            Depth_g      => Depth_c,
            AsyncReset_g => AsyncReset_g,
            Tmr_g        => TmrDistributed_c
        )
        port map (
            Clk       => Clk,
            Rst       => RstTmr,
            In_Data   => (0 to 2 => In_Data),
            In_Valid  => (0 to 2 => In_Valid),
            In_Ready  => In_ReadyTmr,
            In_Level  => In_LevelTmr,
            Out_Data  => Out_DataTmr,
            Out_Valid => Out_ValidTmr,
            Out_Ready => (0 to 2 => Out_Ready),
            Out_Level => Out_LevelTmr
        );

    -- Majority of the copies
    In_Ready  <= tmrVote(In_ReadyTmr);
    In_Level  <= tmrVote(In_LevelTmr);
    Out_Data  <= tmrVote(Out_DataTmr);
    Out_Valid <= tmrVote(Out_ValidTmr);
    Out_Level <= tmrVote(Out_LevelTmr);

    -----------------------------------------------------------------------------------------------
    -- Clock
    -----------------------------------------------------------------------------------------------
    Clk <= not Clk after 0.5 * ClockPeriod_c;

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 1 ms);

    p_control : process is
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until falling_edge(Clk);
            In_Valid  <= '0';
            Out_Ready <= '0';
            Rst       <= '1';
            wait for 5 * ClockPeriod_c;
            wait until falling_edge(Clk);
            Rst       <= '0';
            wait for 5 * ClockPeriod_c;

            -- An upset of one copy at a time is masked: content and levels are kept
            if run("Upset-Single") then

                for c in 0 to 2 loop
                    writeWords(10 * c + 1, 10 * c + 5, In_Data, In_Valid);
                    wait for 3 * ClockPeriod_c;
                    upset(oneCopy(c), UpsetCopies, UpsetReq);
                    check_equal(In_Level, 5, "In_Level after upset of copy " & integer'image(c));
                    check_equal(Out_Level, 5, "Out_Level after upset of copy " & integer'image(c));

                    -- Read the five words
                    wait until falling_edge(Clk);

                    for i in 1 to 5 loop
                        check_equal(Out_Valid, '1', "Out_Valid, copy " & integer'image(c));
                        check_equal(Out_Data, 10 * c + i, "Out_Data, copy " & integer'image(c));
                        Out_Ready <= '1';
                        wait until falling_edge(Clk);
                        Out_Ready <= '0';
                        wait until falling_edge(Clk);
                    end loop;

                    check_equal(Out_Valid, '0', "Out_Valid after reading, copy " & integer'image(c));
                    check_equal(In_Level, 0, "In_Level after reading, copy " & integer'image(c));
                end loop;

            -- Upsets of every copy in turn while data streams through the FIFO
            elsif run("Upset-Streaming") then
                Streaming <= true;
                Out_Ready <= '1';
                wait until falling_edge(Clk);
                In_Valid  <= '1';

                for i in 0 to Words_c - 1 loop
                    In_Data <= toUslv(i, DataWidth_c);
                    if i mod 20 = 10 then
                        UpsetCopies <= oneCopy((i / 20) mod 3);
                        UpsetReq    <= UpsetReq + 1;
                    end if;
                    wait until falling_edge(Clk);
                end loop;

                In_Valid  <= '0';
                wait for 10 * ClockPeriod_c;
                check_equal(RxCount, Words_c, "Words lost or added");
                Streaming <= false;

            -- An upset of two copies at the same time is visible: the FIFO is empty afterwards (this proves that the
            -- injection reaches every copy)
            elsif run("Upset-Double") then

                for c in 0 to 2 loop
                    writeWords(1, 5, In_Data, In_Valid);
                    wait for 3 * ClockPeriod_c;
                    check_equal(In_Level, 5, "In_Level before upset");
                    upset(not oneCopy(c), UpsetCopies, UpsetReq);
                    check_equal(In_Level, 0, "In_Level after upset of all copies but " & integer'image(c));
                    check_equal(Out_Valid, '0', "Out_Valid after upset of all copies but " & integer'image(c));
                end loop;

            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Output checker of the streaming test (the words count up from zero)
    -----------------------------------------------------------------------------------------------
    p_check : process (Clk) is
    begin
        if rising_edge(Clk) then
            if Rst = '1' then
                RxCount <= 0;
            elsif Out_Valid = '1' and Out_Ready = '1' and Streaming then
                check_equal(Out_Data, RxCount, "Out_Data of the stream");
                RxCount <= RxCount + 1;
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
                wait for 0.25 * ClockPeriod_c;
                UpsetRst(c) <= '1';
                wait until rising_edge(Clk);
                wait for 0.25 * ClockPeriod_c;
                UpsetRst(c) <= '0';
            end if;
        end process;

        RstTmr(c) <= Rst or UpsetRst(c);

    end generate;

end architecture;
