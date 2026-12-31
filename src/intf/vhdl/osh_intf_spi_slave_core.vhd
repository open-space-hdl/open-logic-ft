---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024-2025 by Oliver Bruendler, Switzerland
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a simple SPI-slave
--
-- Documentation: doc/intf/osh_intf_spi_slave.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_intf_spi_slave of Open Logic.
-- Wrappers:
--   osh_intf_spi_slave               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_intf_spi_slave_dtmr          ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_intf_spi_slave_core is
    generic (
        TransWidth_g              : positive              := 32;
        SpiCpol_g                 : natural range 0 to 1  := 0;
        SpiCpha_g                 : natural range 0 to 1  := 0;
        LsbFirst_g                : boolean               := false;
        ConsecutiveTransactions_g : boolean               := false;
        InternalTriState_g        : boolean               := true;
        SyncStages_g              : positive range 2 to 4 := 2;
        Tmr_g                     : tmr_mode_t            := TmrNone_c
    );
    port (
        -- Control Signals
        Clk           : in    std_logic;
        Rst           : in    tmr_sl_t(Tmr_g'range);
        -- RX Data
        Rx_Valid      : out   tmr_sl_t(Tmr_g'range);
        Rx_Data       : out   tmr_slv_t(Tmr_g'range)(TransWidth_g - 1 downto 0);
        -- TX Data
        Tx_Valid      : in    tmr_sl_t(Tmr_g'range)                             := (others => '1');
        Tx_Ready      : out   tmr_sl_t(Tmr_g'range);
        Tx_Data       : in    tmr_slv_t(Tmr_g'range)(TransWidth_g - 1 downto 0) := (others => (others => '0'));
        -- Response Interface
        Resp_Valid    : out   tmr_sl_t(Tmr_g'range);
        Resp_Sent     : out   tmr_sl_t(Tmr_g'range);
        Resp_Aborted  : out   tmr_sl_t(Tmr_g'range);
        Resp_CleanEnd : out   tmr_sl_t(Tmr_g'range);
        -- SPI
        Spi_Sclk      : in    tmr_sl_t(Tmr_g'range);
        Spi_Mosi      : in    tmr_sl_t(Tmr_g'range)                             := (others => '0');
        Spi_Cs_n      : in    tmr_sl_t(Tmr_g'range);
        -- Miso with internal Tristate
        Spi_Miso      : out   tmr_sl_t(Tmr_g'range);
        -- Miso with external Tristate
        Spi_Miso_o    : out   tmr_sl_t(Tmr_g'range);
        Spi_Miso_t    : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_intf_spi_slave_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Types ***
    type State_t is (Idle_s, LatchTx_s, WaitSampleEdge_s, WaitInactiveEdge_s, WaitCsHigh_s);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        SpiCsnLast      : std_logic;
        SpiSclkLast     : std_logic;
        State           : State_t;
        Tx_Ready        : std_logic;
        SpiMisoData     : std_logic;
        SpiMisoTristate : std_logic;
        BitCnt          : integer range 0 to TransWidth_g;
        ShiftReg        : std_logic_vector(TransWidth_g - 1 downto 0);
        IsConsecutive   : boolean;
        Rx_Valid        : std_logic;
        Rx_Data         : std_logic_vector(TransWidth_g - 1 downto 0);
        Resp_Sent       : std_logic;
        Resp_Aborted    : std_logic;
        Resp_Valid      : std_logic;
        Resp_CleanEnd   : std_logic;
        RxOutput        : std_logic;
        DataLatched     : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : State_t) return State_t is
    begin
        return State_t'val(tmrVote(State_t'pos(a), State_t'pos(b), State_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            SpiCsnLast      => tmrVote(Regs(0).SpiCsnLast, Regs(1).SpiCsnLast, Regs(2).SpiCsnLast),
            SpiSclkLast     => tmrVote(Regs(0).SpiSclkLast, Regs(1).SpiSclkLast, Regs(2).SpiSclkLast),
            State           => tmrVote(Regs(0).State, Regs(1).State, Regs(2).State),
            Tx_Ready        => tmrVote(Regs(0).Tx_Ready, Regs(1).Tx_Ready, Regs(2).Tx_Ready),
            SpiMisoData     => tmrVote(Regs(0).SpiMisoData, Regs(1).SpiMisoData, Regs(2).SpiMisoData),
            SpiMisoTristate => tmrVote(Regs(0).SpiMisoTristate, Regs(1).SpiMisoTristate, Regs(2).SpiMisoTristate),
            BitCnt          => tmrVote(Regs(0).BitCnt, Regs(1).BitCnt, Regs(2).BitCnt),
            ShiftReg        => tmrVote(Regs(0).ShiftReg, Regs(1).ShiftReg, Regs(2).ShiftReg),
            IsConsecutive   => tmrVote(Regs(0).IsConsecutive, Regs(1).IsConsecutive, Regs(2).IsConsecutive),
            Rx_Valid        => tmrVote(Regs(0).Rx_Valid, Regs(1).Rx_Valid, Regs(2).Rx_Valid),
            Rx_Data         => tmrVote(Regs(0).Rx_Data, Regs(1).Rx_Data, Regs(2).Rx_Data),
            Resp_Sent       => tmrVote(Regs(0).Resp_Sent, Regs(1).Resp_Sent, Regs(2).Resp_Sent),
            Resp_Aborted    => tmrVote(Regs(0).Resp_Aborted, Regs(1).Resp_Aborted, Regs(2).Resp_Aborted),
            Resp_Valid      => tmrVote(Regs(0).Resp_Valid, Regs(1).Resp_Valid, Regs(2).Resp_Valid),
            Resp_CleanEnd   => tmrVote(Regs(0).Resp_CleanEnd, Regs(1).Resp_CleanEnd, Regs(2).Resp_CleanEnd),
            RxOutput        => tmrVote(Regs(0).RxOutput, Regs(1).RxOutput, Regs(2).RxOutput),
            DataLatched     => tmrVote(Regs(0).DataLatched, Regs(1).DataLatched, Regs(2).DataLatched)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Instantiation Signals ***
    signal SpiMosi_i : tmr_sl_t(Tmr_g'range);
    signal SpiSclk_i : tmr_sl_t(Tmr_g'range);
    signal SpiCsn_i  : tmr_sl_t(Tmr_g'range);

    -- *** Constants ***
    constant TxIdx_c : integer := choose(LsbFirst_g, 0, TransWidth_g - 1);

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
        report "osh_intf_spi_slave_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Proccess
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v               : TwoProcess_r;
            variable CsnRe_v, CsnFe_v   : std_logic;
            variable SclkRe_v, SclkFe_v : std_logic;
            variable SampleEdge_v       : std_logic;
            variable TrasmitEdge_v      : std_logic;
            variable LeaveState_v       : boolean;
        begin
            -- *** hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Default Values ***
            CsnRe_v         := '0';
            CsnFe_v         := '0';
            SclkRe_v        := '0';
            SclkFe_v        := '0';
            LeaveState_v    := false;
            v.Rx_Valid      := '0';
            v.Resp_Sent     := '0';
            v.Resp_Aborted  := '0';
            v.Resp_Valid    := '0';
            v.RxOutput      := '0';
            v.Resp_CleanEnd := '0';

            -- *** Edge Detections ***
            if SpiCsn_i(copy) /= to01(c.SpiCsnLast) then
                CsnRe_v := SpiCsn_i(copy);
                CsnFe_v := not SpiCsn_i(copy);
            end if;
            v.SpiCsnLast := SpiCsn_i(copy);
            if SpiSclk_i(copy) /= to01(c.SpiSclkLast) then
                SclkRe_v := SpiSclk_i(copy);
                SclkFe_v := not SpiSclk_i(copy);
            end if;
            v.SpiSclkLast := SpiSclk_i(copy);
            -- Define Clock Edges
            if SpiCpol_g = SpiCpha_g then
                SampleEdge_v  := SclkRe_v;
                TrasmitEdge_v := SclkFe_v;
            else
                SampleEdge_v  := SclkFe_v;
                TrasmitEdge_v := SclkRe_v;
            end if;

            -- *** State Machine ***
            case c.State is
                when Idle_s =>
                    -- In idle MISO is tristated
                    v.SpiMisoTristate := '1';
                    -- Acquire Tx data on falling edge of CS (transaction start)
                    if CsnFe_v = '1' then
                        v.State       := LatchTx_s;
                        v.DataLatched := '0';
                        v.Tx_Ready    := '1';
                    end if;
                    -- First Transaction is not Consecutive
                    v.IsConsecutive := false;

                when LatchTx_s =>
                    v.BitCnt := 0;
                    -- Latch data
                    if Tx_Valid(copy) = '1' and c.Tx_Ready = '1' then
                        v.ShiftReg    := Tx_Data(copy);
                        v.Tx_Ready    := '0';
                        v.DataLatched := '1';
                        -- Apply output data immediately after data was latched
                        v.SpiMisoData := Tx_Data(copy)(TxIdx_c);
                    end if;
                    -- For CPHA=0, data bust be valid on falling edge of CS immediately
                    if SpiCpha_g = 0 and not c.IsConsecutive then
                        LeaveState_v := true;
                    -- For CPHA=1, data must be valid latest on transmit edge of SCLK
                    -- Same applies for Consecutive Transactions
                    else
                        if TrasmitEdge_v = '1' then
                            LeaveState_v := true;
                        end if;
                    end if;
                    -- Leaving the state
                    if LeaveState_v then
                        v.State := WaitSampleEdge_s;
                        -- Data was not present in time
                        if c.DataLatched = '0' and Tx_Valid(copy) = '0' then
                            v.ShiftReg := (others => '0');
                        end if;
                        v.Tx_Ready := '0';
                        -- Apply first data bit
                        v.SpiMisoData     := v.ShiftReg(TxIdx_c);
                        v.SpiMisoTristate := '0';
                    end if;

                when WaitSampleEdge_s =>
                    if SampleEdge_v = '1' then
                        if LsbFirst_g = false then
                            v.ShiftReg    := c.ShiftReg(c.ShiftReg'high - 1 downto 0) & SpiMosi_i(copy);
                            v.SpiMisoData := c.ShiftReg(c.ShiftReg'high-1);
                        else
                            v.ShiftReg    := SpiMosi_i(copy) & c.ShiftReg(c.ShiftReg'high downto 1);
                            v.SpiMisoData := c.ShiftReg(1);
                        end if;
                        -- Last bit
                        if c.BitCnt = TransWidth_g - 1 then
                            -- Suppress needless MISO toggle at the end of a transaction
                            v.SpiMisoData := c.SpiMisoData;
                            -- Output Rx Data
                            v.RxOutput := '1'; -- Done in next cycle to await shift register update
                            -- Transaction completed successfully
                            v.Resp_Valid := '1';
                            v.Resp_Sent  := '1';
                            -- If consecutive transactions are enabled, latch next Tx data
                            if ConsecutiveTransactions_g then
                                v.State       := LatchTx_s;
                                v.DataLatched := '0';
                                v.Tx_Ready    := '1';
                            -- Otherwise, wait for CS to go high
                            else
                                v.State := WaitCsHigh_s;
                            end if;
                        -- Continue with next bit
                        else
                            v.State := WaitInactiveEdge_s;
                        end if;
                    end if;
                    -- After first bit, transactions are consecutive
                    v.IsConsecutive := true;

                when WaitInactiveEdge_s =>
                    -- Transmit on Transmit Edge
                    if TrasmitEdge_v = '1' then
                        v.State  := WaitSampleEdge_s;
                        v.BitCnt := c.BitCnt + 1;
                    end if;

                when WaitCsHigh_s => null;  -- Return to idle is handled after FSM

                -- coverage off
                when others => v.State := Idle_s; -- unreachable code, safe recovery
                -- coverage on
            end case;

            -- Output RX Data
            if c.RxOutput = '1' then
                v.Rx_Valid := '1';
                v.Rx_Data  := c.ShiftReg;
            end if;

            -- Return to idle if CS is high
            if SpiCsn_i(copy) = '1' then
                v.State           := Idle_s;
                v.SpiMisoTristate := '1';
                -- If Cs high is not expected, transaction was aborted
                if c.State /= WaitCsHigh_s and c.State /= Idle_s and c.DataLatched = '1' then
                    v.Resp_Valid   := '1';
                    v.Resp_Aborted := '1';
                -- Otherwise it is a clean-end
                elsif c.State /= Idle_s then
                    v.Resp_Valid    := '1';
                    v.Resp_CleanEnd := '1';
                end if;
            end if;

            -- *** assign signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Outputs
        -------------------------------------------------------------------------------------------
        Rx_Valid(copy)      <= r_vote(copy).Rx_Valid;
        Rx_Data(copy)       <= r_vote(copy).Rx_Data;
        Tx_Ready(copy)      <= r_vote(copy).Tx_Ready;
        Resp_Valid(copy)    <= r_vote(copy).Resp_Valid;
        Resp_Sent(copy)     <= r_vote(copy).Resp_Sent;
        Resp_Aborted(copy)  <= r_vote(copy).Resp_Aborted;
        Resp_CleanEnd(copy) <= r_vote(copy).Resp_CleanEnd;

        -- Inernal Tri-State Buffers
        g_int_tristate : if InternalTriState_g generate
            Spi_Miso(copy) <= r_vote(copy).SpiMisoData when r_vote(copy).SpiMisoTristate = '0' else 'Z';
        end generate;

        -- External Tri-State Buffers
        g_ext_tristate : if not InternalTriState_g generate
            Spi_Miso_o(copy) <= r_vote(copy).SpiMisoData;
            Spi_Miso_t(copy) <= r_vote(copy).SpiMisoTristate;
        end generate;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Proccess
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
                    r(i).SpiCsnLast      <= '1';
                    r(i).State           <= Idle_s;
                    r(i).Tx_Ready        <= '0';
                    r(i).SpiMisoTristate <= '1';
                    r(i).RxOutput        <= '0';
                end if;
            end if;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Component Instantiation
    -----------------------------------------------------------------------------------------------
    -- SPI Input synchronization
    b_sync : block is
        signal SyncIn  : tmr_slv_t(Tmr_g'range)(2 downto 0);
        signal SyncOut : tmr_slv_t(Tmr_g'range)(2 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- Input assembly
            SyncIn(copy)(0) <= Spi_Sclk(copy);
            SyncIn(copy)(1) <= Spi_Mosi(copy);
            SyncIn(copy)(2) <= Spi_Cs_n(copy);

            -- Output disassembly
            SpiSclk_i(copy) <= SyncOut(copy)(0);
            SpiMosi_i(copy) <= SyncOut(copy)(1);
            SpiCsn_i(copy)  <= SyncOut(copy)(2);

        end generate;

        -- Instance
        i_sync : entity work.osh_intf_sync_core
            generic map (
                Width_g      => 3,
                RstLevel_g   => '1',
                SyncStages_g => SyncStages_g,
                Tmr_g        => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                DataAsync => SyncIn,
                DataSync  => SyncOut
            );

    end block;

end architecture;
