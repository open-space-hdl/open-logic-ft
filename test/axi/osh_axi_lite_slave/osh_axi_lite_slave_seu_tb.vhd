---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of osh_axi_lite_slave. A copy of the registers is upset by
-- forcing its reset through a VHDL-2008 external name for one clock cycle, while AXI4-Lite
-- transactions to a register file model are in progress.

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

library osh;
    use osh.osh_base_pkg_math.all;
    use osh.osh_base_pkg_logic.all;
    use osh.osh_axi_pkg_protocol.all;
    use osh.osh_base_pkg_tmr.all;

library work;
    use work.olo_test_pkg_axi.all;
    use work.olo_test_axi_master_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity osh_axi_lite_slave_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean := false
    );
end entity;

architecture sim of osh_axi_lite_slave_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- AXI Definition
    -----------------------------------------------------------------------------------------------
    constant IdWidth_c   : integer := 0;
    constant AddrWidth_c : integer := 8;
    constant UserWidth_c : integer := 0;
    constant DataWidth_c : integer := 32;
    constant ByteWidth_c : integer := DataWidth_c/8;
    constant Regs_c      : integer := 8;

    subtype IdRange_c   is natural range IdWidth_c-1 downto 0;
    subtype AddrRange_c is natural range AddrWidth_c-1 downto 0;
    subtype UserRange_c is natural range UserWidth_c-1 downto 0;
    subtype DataRange_c is natural range DataWidth_c-1 downto 0;
    subtype ByteRange_c is natural range ByteWidth_c-1 downto 0;

    signal AxiMs : axi_ms_t (ar_id(IdRange_c), aw_id(IdRange_c),
                              ar_addr(AddrRange_c), aw_addr(AddrRange_c),
                              ar_user(UserRange_c), aw_user(UserRange_c), w_user(UserRange_c),
                              w_data(DataRange_c),
                              w_strb(ByteRange_c));

    signal AxiSm : axi_sm_t (r_id(IdRange_c), b_id(IdRange_c),
                              r_user(UserRange_c), b_user(UserRange_c),
                              r_data(DataRange_c));

    -----------------------------------------------------------------------------------------------
    -- TB Defnitions
    -----------------------------------------------------------------------------------------------
    constant Clk_Frequency_c : real := 100.0e6;
    constant Clk_Period_c    : time := (1 sec) / Clk_Frequency_c;

    -- *** Verification Compnents ***
    constant AxiMaster_c : olo_test_axi_master_t := new_olo_test_axi_master (
        data_width => DataWidth_c,
        addr_width => AddrWidth_c,
        id_width => IdWidth_c
    );

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk : std_logic := '0';
    signal Rst : std_logic := '1';

    -- Register Interface
    signal Rb_Addr    : std_logic_vector(AddrWidth_c - 1 downto 0);
    signal Rb_Wr      : std_logic;
    signal Rb_ByteEna : std_logic_vector(ByteWidth_c - 1 downto 0);
    signal Rb_WrData  : std_logic_vector(DataWidth_c - 1 downto 0);
    signal Rb_Rd      : std_logic;
    signal Rb_RdData  : std_logic_vector(DataWidth_c - 1 downto 0) := (others => '0');
    signal Rb_RdValid : std_logic                                  := '0';

    -- Ports of the DUT, one element per copy
    signal ArReadyTmr    : tmr_sl_t(0 to 2);
    signal RDataTmr      : tmr_slv_t(0 to 2)(DataRange_c);
    signal RRespTmr      : tmr_slv_t(0 to 2)(1 downto 0);
    signal RValidTmr     : tmr_sl_t(0 to 2);
    signal AwReadyTmr    : tmr_sl_t(0 to 2);
    signal WReadyTmr     : tmr_sl_t(0 to 2);
    signal BRespTmr      : tmr_slv_t(0 to 2)(1 downto 0);
    signal BValidTmr     : tmr_sl_t(0 to 2);
    signal Rb_AddrTmr    : tmr_slv_t(0 to 2)(AddrWidth_c - 1 downto 0);
    signal Rb_WrTmr      : tmr_sl_t(0 to 2);
    signal Rb_ByteEnaTmr : tmr_slv_t(0 to 2)(ByteWidth_c - 1 downto 0);
    signal Rb_WrDataTmr  : tmr_slv_t(0 to 2)(DataWidth_c - 1 downto 0);
    signal Rb_RdTmr      : tmr_sl_t(0 to 2);
    signal RstTmr        : tmr_sl_t(0 to 2);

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

    -- Content of register r
    function regValue (r : natural) return unsigned is
    begin
        return to_unsigned(16#1234567# * (r + 3), DataWidth_c);
    end function;

begin

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 1 ms);

    p_control : process is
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

            -- An upset of one copy at a time, at every phase of the transactions, is masked: every write reaches the
            -- register file and every read returns the written value. The upsets are at least three clock cycles
            -- apart: with the asynchronous reset a copy keeps its reset value until the clock edge after the release,
            -- so upsets one clock cycle apart could hit two copies at the same time.
            if run("Upset-Single") then

                for r in 0 to Regs_c - 1 loop
                    push_single_write(net, AxiMaster_c, to_unsigned(4 * r, AddrWidth_c), regValue(r));
                    UpsetCopies <= oneCopy(r mod 3);
                    UpsetReq    <= UpsetReq + 1;
                    wait for (r mod 5 + 3) * Clk_Period_c;
                end loop;

                wait_until_idle(net, as_sync(AxiMaster_c));

                for r in 0 to Regs_c - 1 loop
                    expect_single_read(net, AxiMaster_c, to_unsigned(4 * r, AddrWidth_c), regValue(r));
                    UpsetCopies <= oneCopy((r + 1) mod 3);
                    UpsetReq    <= UpsetReq + 1;
                    wait for (r mod 5 + 3) * Clk_Period_c;
                end loop;

                wait_until_idle(net, as_sync(AxiMaster_c));

            -- An upset of two copies at the same time is visible: the address register is reset (proves that the
            -- injection reaches every copy)
            elsif run("Upset-Double") then

                for c in 0 to 2 loop
                    push_single_write(net, AxiMaster_c, to_unsigned(4 * (c + 1), AddrWidth_c), regValue(c));
                    wait_until_idle(net, as_sync(AxiMaster_c));
                    wait until falling_edge(Clk);
                    check_equal(Rb_Addr, 4 * (c + 1), "Rb_Addr before upset");
                    UpsetCopies <= not oneCopy(c);
                    UpsetReq    <= UpsetReq + 1;
                    wait for 5 * Clk_Period_c;
                    check_equal(Rb_Addr, 0, "Rb_Addr after upset of all copies but " & integer'image(c));
                end loop;

            end if;

            wait for 1 us;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Register file model (read data one clock cycle after the read strobe)
    -----------------------------------------------------------------------------------------------
    p_regfile : process (Clk) is
        type Regs_t is array (0 to Regs_c - 1) of std_logic_vector(DataWidth_c - 1 downto 0);

        variable Regs_v : Regs_t := (others => (others => '0'));
        variable Idx_v  : natural;
    begin
        if rising_edge(Clk) then
            Rb_RdValid <= '0';
            Idx_v      := (fromUslv(Rb_Addr) / 4) mod Regs_c;
            if Rb_Wr = '1' then
                Regs_v(Idx_v) := Rb_WrData;
            end if;
            if Rb_Rd = '1' then
                Rb_RdData  <= Regs_v(Idx_v);
                Rb_RdValid <= '1';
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
    i_dut : entity osh.osh_axi_lite_slave_core
        generic map (
            AxiAddrWidth_g      => AddrWidth_c,
            AxiDataWidth_g      => DataWidth_c,
            AsyncReset_g        => AsyncReset_g,
            Tmr_g               => TmrDistributed_c
        )
        port map (
            -- System
            Clk                 => Clk,
            Rst                 => RstTmr,
            -- Read address channel
            S_AxiLite_ArAddr    => (0 to 2 => AxiMs.ar_addr),
            S_AxiLite_ArValid   => (0 to 2 => AxiMs.ar_valid),
            S_AxiLite_ArReady   => ArReadyTmr,
            -- Read data channel
            S_AxiLite_RData     => RDataTmr,
            S_AxiLite_RResp     => RRespTmr,
            S_AxiLite_RValid    => RValidTmr,
            S_AxiLite_RReady    => (0 to 2 => AxiMs.r_ready),
            -- Write address channel
            S_AxiLite_AwAddr    => (0 to 2 => AxiMs.aw_addr),
            S_AxiLite_AwValid   => (0 to 2 => AxiMs.aw_valid),
            S_AxiLite_AwReady   => AwReadyTmr,
            -- Write data channel
            S_AxiLite_WData     => (0 to 2 => AxiMs.w_data),
            S_AxiLite_WStrb     => (0 to 2 => AxiMs.w_strb),
            S_AxiLite_WValid    => (0 to 2 => AxiMs.w_valid),
            S_AxiLite_WReady    => WReadyTmr,
            -- Write response channel
            S_AxiLite_BResp     => BRespTmr,
            S_AxiLite_BValid    => BValidTmr,
            S_AxiLite_BReady    => (0 to 2 => AxiMs.b_ready),
            -- Register Interface
            Rb_Addr             => Rb_AddrTmr,
            Rb_Wr               => Rb_WrTmr,
            Rb_ByteEna          => Rb_ByteEnaTmr,
            Rb_WrData           => Rb_WrDataTmr,
            Rb_Rd               => Rb_RdTmr,
            Rb_RdData           => (0 to 2 => Rb_RdData),
            Rb_RdValid          => (0 to 2 => Rb_RdValid)
        );

    -- Majority of the copies
    AxiSm.ar_ready <= tmrVote(ArReadyTmr);
    AxiSm.r_data   <= tmrVote(RDataTmr);
    AxiSm.r_resp   <= tmrVote(RRespTmr);
    AxiSm.r_valid  <= tmrVote(RValidTmr);
    AxiSm.aw_ready <= tmrVote(AwReadyTmr);
    AxiSm.w_ready  <= tmrVote(WReadyTmr);
    AxiSm.b_resp   <= tmrVote(BRespTmr);
    AxiSm.b_valid  <= tmrVote(BValidTmr);
    Rb_Addr        <= tmrVote(Rb_AddrTmr);
    Rb_Wr          <= tmrVote(Rb_WrTmr);
    Rb_ByteEna     <= tmrVote(Rb_ByteEnaTmr);
    Rb_WrData      <= tmrVote(Rb_WrDataTmr);
    Rb_Rd          <= tmrVote(Rb_RdTmr);

    -----------------------------------------------------------------------------------------------
    -- Verification Components
    -----------------------------------------------------------------------------------------------
    vc_master : entity work.olo_test_axi_lite_master_vc
        generic map (
            Instance => AxiMaster_c
        )
        port map (
            Clk    => Clk,
            Axi_Ms => AxiMs,
            Axi_Sm => AxiSm
        );

    -----------------------------------------------------------------------------------------------
    -- Upset injection: the registers of the selected copies are reset for one clock cycle
    -----------------------------------------------------------------------------------------------
    g_upset : for c in 0 to 2 generate

        p_upset : process is
        begin
            wait on UpsetReq;
            if UpsetCopies(c) = '1' then
                wait until rising_edge(Clk);
                wait for 0.25 * Clk_Period_c;
                UpsetRst(c) <= '1';
                wait until rising_edge(Clk);
                wait for 0.25 * Clk_Period_c;
                UpsetRst(c) <= '0';
            end if;
        end process;

        RstTmr(c) <= Rst or UpsetRst(c);

    end generate;

end architecture;
