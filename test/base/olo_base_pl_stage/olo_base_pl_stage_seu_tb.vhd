---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of olo_base_pl_stage. A copy of the registers of a stage is
-- upset by forcing its reset through a VHDL-2008 external name for one clock cycle.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;
    context vunit_lib.com_context;
    context vunit_lib.vc_context;

library olo;
    use olo.olo_base_pkg_math.all;
    use olo.olo_base_pkg_logic.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity olo_base_pl_stage_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean := false;
        UseReady_g   : boolean := true
    );
end entity;

architecture sim of olo_base_pl_stage_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant DataWidth_c : integer := 16;
    constant Stages_c    : integer := 2;
    constant Words_c     : integer := 200;

    -----------------------------------------------------------------------------------------------
    -- TB Defnitions
    -----------------------------------------------------------------------------------------------
    constant Clk_Frequency_c : real := 100.0e6;
    constant Clk_Period_c    : time := (1 sec) / Clk_Frequency_c;

    -- *** Verification Compnents ***
    constant AxisMaster_c : axi_stream_master_t := new_axi_stream_master (
        data_length => DataWidth_c
    );
    constant AxisSlave_c  : axi_stream_slave_t  := new_axi_stream_slave (
        data_length => DataWidth_c,
        stall_config => new_stall_config(choose(UseReady_g, 0.3, 0.0), 0, 5)
    );

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk       : std_logic := '0';
    signal Rst       : std_logic := '1';
    signal In_Valid  : std_logic;
    signal In_Ready  : std_logic;
    signal In_Data   : std_logic_vector(DataWidth_c - 1 downto 0);
    signal Out_Valid : std_logic;
    signal Out_Ready : std_logic;
    signal Out_Data  : std_logic_vector(DataWidth_c - 1 downto 0);

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                  := 0;
    signal UpsetCopies : std_logic_vector(0 to 2) := "000";
    signal UpsetStage  : natural range 0 to 1     := 0;
    signal OutCount    : natural                  := 0;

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
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 1 ms);

    p_control : process is
        variable Count_v : natural;
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until rising_edge(Clk);
            Rst <= '1';
            wait for 100 ns;
            wait until rising_edge(Clk);
            Rst <= '0';
            wait until rising_edge(Clk);

            -- An upset of one copy at a time is masked: every word arrives
            if run("Upset-Single") then

                for i in 0 to Words_c - 1 loop
                    push_axi_stream(net, AxisMaster_c, toUslv(i, DataWidth_c));
                    check_axi_stream(net, AxisSlave_c, toUslv(i, DataWidth_c), blocking => false, msg => "data " & integer'image(i));
                end loop;

                -- Upsets of every copy of both stages while the words pass
                for i in 0 to 11 loop
                    wait for 13 * Clk_Period_c;
                    UpsetStage  <= i mod Stages_c;
                    UpsetCopies <= oneCopy(i mod 3);
                    UpsetReq    <= UpsetReq + 1;
                end loop;

                wait_until_idle(net, as_sync(AxisMaster_c));
                wait_until_idle(net, as_sync(AxisSlave_c));

            -- An upset of two copies of the last stage at the same time is visible: a word is lost (proves that the
            -- injection reaches every copy)
            elsif run("Upset-Double") then

                for c in 0 to 2 loop
                    -- One word waits at the output (with ready) or a stream passes (without ready)
                    if UseReady_g then
                        push_axi_stream(net, AxisMaster_c, toUslv(c, DataWidth_c));
                        wait for 10 * Clk_Period_c;
                        wait until falling_edge(Clk);
                        check_equal(Out_Valid, '1', "Out_Valid before upset");
                        UpsetStage  <= Stages_c - 1;
                        UpsetCopies <= not oneCopy(c);
                        UpsetReq    <= UpsetReq + 1;
                        wait for 5 * Clk_Period_c;
                        check_equal(Out_Valid, '0', "Out_Valid after upset of all copies but " & integer'image(c));
                    else

                        for i in 0 to 19 loop
                            push_axi_stream(net, AxisMaster_c, toUslv(i, DataWidth_c));
                        end loop;

                        Count_v     := OutCount;
                        wait until rising_edge(Clk) and In_Valid = '1';
                        wait for 5 * Clk_Period_c;
                        UpsetStage  <= Stages_c - 1;
                        UpsetCopies <= not oneCopy(c);
                        UpsetReq    <= UpsetReq + 1;
                        wait_until_idle(net, as_sync(AxisMaster_c));
                        wait for 10 * Clk_Period_c;
                        check(OutCount - Count_v < 20, "No word lost by the upset of all copies but " & integer'image(c));
                        check(OutCount - Count_v >= 18, "Words lost apart from the upset of all copies but " & integer'image(c));
                    end if;
                end loop;

            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Count of output words (without ready)
    -----------------------------------------------------------------------------------------------
    p_count : process (Clk) is
    begin
        if rising_edge(Clk) then
            if Rst = '1' then
                OutCount <= 0;
            elsif Out_Valid = '1' then
                OutCount <= OutCount + 1;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------------------------------
    -- Clock
    -----------------------------------------------------------------------------------------------
    Clk <= not Clk after 0.5*Clk_Period_c;

    -----------------------------------------------------------------------------------------------
    -- DUT
    -----------------------------------------------------------------------------------------------
    i_dut : entity olo.olo_base_pl_stage
        generic map (
            Width_g      => DataWidth_c,
            UseReady_g   => UseReady_g,
            Stages_g     => Stages_c,
            AsyncReset_g => AsyncReset_g,
            Tmr_g        => true
        )
        port map (
            Clk         => Clk,
            Rst         => Rst,
            In_Valid    => In_Valid,
            In_Ready    => In_Ready,
            In_Data     => In_Data,
            Out_Valid   => Out_Valid,
            Out_Ready   => Out_Ready,
            Out_Data    => Out_Data
        );

    -----------------------------------------------------------------------------------------------
    -- Verification Components
    -----------------------------------------------------------------------------------------------
    vc_stimuli : entity vunit_lib.axi_stream_master
        generic map (
            Master => AxisMaster_c
        )
        port map (
            AClk   => Clk,
            TValid => In_Valid,
            TReady => In_Ready,
            TData  => In_Data
        );

    vc_response : entity vunit_lib.axi_stream_slave
        generic map (
            Slave => AxisSlave_c
        )
        port map (
            AClk   => Clk,
            TValid => Out_Valid,
            TReady => Out_Ready,
            TData  => Out_Data
        );

    -----------------------------------------------------------------------------------------------
    -- Upset injection: the reset of the selected copies of the selected stage is forced for one clock cycle
    -----------------------------------------------------------------------------------------------
    g_stage : for s in 0 to Stages_c - 1 generate

        g_copy : for c in 0 to 2 generate

            -- Path of the copy depends on the stage type
            g_rdy : if UseReady_g generate

                p_upset : process is
                    alias CopyRst is << signal .olo_base_pl_stage_seu_tb.i_dut.g_nonzero.g_stages(s).i_stg.g_rdy.g_reg_tmr.g_copy(c).CopyRst :
                        std_logic >>;
                begin
                    wait on UpsetReq;
                    if UpsetStage = s and UpsetCopies(c) = '1' then
                        wait until rising_edge(Clk);
                        wait for 0.25 * Clk_Period_c;
                        CopyRst <= force '1';
                        wait until rising_edge(Clk);
                        wait for 0.25 * Clk_Period_c;
                        CopyRst <= release;
                    end if;
                end process;

            end generate;

            g_nrdy : if not UseReady_g generate

                p_upset : process is
                    alias CopyRst is << signal .olo_base_pl_stage_seu_tb.i_dut.g_nonzero.g_stages(s).i_stg.g_nrdy.g_reg_tmr.g_copy(c).CopyRst :
                        std_logic >>;
                begin
                    wait on UpsetReq;
                    if UpsetStage = s and UpsetCopies(c) = '1' then
                        wait until rising_edge(Clk);
                        wait for 0.25 * Clk_Period_c;
                        CopyRst <= force '1';
                        wait until rising_edge(Clk);
                        wait for 0.25 * Clk_Period_c;
                        CopyRst <= release;
                    end if;
                end process;

            end generate;

        end generate;

    end generate;

end architecture;
