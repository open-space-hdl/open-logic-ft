---------------------------------------------------------------------------------------------------
--  Copyright (c) 2024 by Oliver Bruendler, Switzerland
--  Authors: Oliver Bruendler, Franz Herzog
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a simple UART.
--
-- Documentation: doc/intf/osh_intf_uart.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_intf_uart of Open Logic.
-- Wrappers:
--   osh_intf_uart                    plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_intf_uart_dtmr               ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_intf_uart_core is
    generic (
        ClkFreq_g    : real;
        BaudRate_g   : real                  := 115.2e3;
        DataBits_g   : positive range 7 to 9 := 8;
        StopBits_g   : string                := "1";
        Parity_g     : string                := "none";
        SyncStages_g : positive range 2 to 4 := 2;
        Tmr_g        : tmr_mode_t            := TmrNone_c
    );
    port (
        -- Control Signals
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Tx Data
        Tx_Valid       : in    tmr_sl_t(Tmr_g'range)                           := (others => '0');
        Tx_Ready       : out   tmr_sl_t(Tmr_g'range);
        Tx_Data        : in    tmr_slv_t(Tmr_g'range)(DataBits_g - 1 downto 0) := (others => (others => '0'));
        -- Rx Data
        Rx_Valid       : out   tmr_sl_t(Tmr_g'range);
        Rx_Data        : out   tmr_slv_t(Tmr_g'range)(DataBits_g - 1 downto 0);
        Rx_ParityError : out   tmr_sl_t(Tmr_g'range);
        -- UART Interface
        Uart_Tx        : out   tmr_sl_t(Tmr_g'range);
        Uart_Rx        : in    tmr_sl_t(Tmr_g'range)                           := (others => '1')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_intf_uart_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Types ***
    type StateTx_t is (Reset_s, Idle_s, Data_s, Stop_s);
    type StateRx_t is (Idle_s, Start_s, Data_s, Parity_s, Stop_s);

    -- *** Constants ***
    function parityBit (Data : std_logic_vector) return std_logic is
        variable Parity_v : std_logic := '0';
    begin
        if compareNoCase(Parity_g, "none") then
            return '0';
        end if;

        -- Calculate Parity
        for i in Data'range loop
            Parity_v := Parity_v xor Data(i);
        end loop;

        if compareNoCase(Parity_g, "even") then
            return Parity_v;
        else
            return not Parity_v;
        end if;
    end function;

    function stopStrobeCount return natural is
    begin
        if compareNoCase(StopBits_g, "1") then
            return 2;
        elsif compareNoCase(StopBits_g, "1.5") then
            return 3;
        else
            return 4;
        end if;
    end function;

    function transmitBits return natural is
        variable Bits_v : natural := DataBits_g;
    begin
        -- Start Bit
        Bits_v := Bits_v + 1;
        -- Parity Bit
        if not compareNoCase(Parity_g, "none") then
            Bits_v := Bits_v + 1;
        end if;
        return Bits_v;
    end function;

    -- *** Two Process Method ***
    type TwoProcess_r is record
        -- TX
        StateTx        : StateTx_t;
        TxCount        : natural range 0 to transmitBits*2 - 1;
        Tx_Ready       : std_logic;
        TxSync         : std_logic;
        TxSyncLast     : std_logic;
        TxShiftReg     : std_logic_vector(DataBits_g+1 downto 0);
        Uart_Tx        : std_logic;
        -- RX
        StateRx        : StateRx_t;
        RxCount        : natural range 0 to DataBits_g*2 - 1;
        RxSync         : std_logic;
        RxShiftReg     : std_logic_vector(DataBits_g-1 downto 0);
        Rx_ParityError : std_logic;
        Rx_Valid       : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : StateTx_t) return StateTx_t is
    begin
        return StateTx_t'val(tmrVote(StateTx_t'pos(a), StateTx_t'pos(b), StateTx_t'pos(c)));
    end function;

    function tmrVote (a, b, c : StateRx_t) return StateRx_t is
    begin
        return StateRx_t'val(tmrVote(StateRx_t'pos(a), StateRx_t'pos(b), StateRx_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            StateTx        => tmrVote(Regs(0).StateTx, Regs(1).StateTx, Regs(2).StateTx),
            TxCount        => tmrVote(Regs(0).TxCount, Regs(1).TxCount, Regs(2).TxCount),
            Tx_Ready       => tmrVote(Regs(0).Tx_Ready, Regs(1).Tx_Ready, Regs(2).Tx_Ready),
            TxSync         => tmrVote(Regs(0).TxSync, Regs(1).TxSync, Regs(2).TxSync),
            TxSyncLast     => tmrVote(Regs(0).TxSyncLast, Regs(1).TxSyncLast, Regs(2).TxSyncLast),
            TxShiftReg     => tmrVote(Regs(0).TxShiftReg, Regs(1).TxShiftReg, Regs(2).TxShiftReg),
            Uart_Tx        => tmrVote(Regs(0).Uart_Tx, Regs(1).Uart_Tx, Regs(2).Uart_Tx),
            StateRx        => tmrVote(Regs(0).StateRx, Regs(1).StateRx, Regs(2).StateRx),
            RxCount        => tmrVote(Regs(0).RxCount, Regs(1).RxCount, Regs(2).RxCount),
            RxSync         => tmrVote(Regs(0).RxSync, Regs(1).RxSync, Regs(2).RxSync),
            RxShiftReg     => tmrVote(Regs(0).RxShiftReg, Regs(1).RxShiftReg, Regs(2).RxShiftReg),
            Rx_ParityError => tmrVote(Regs(0).Rx_ParityError, Regs(1).Rx_ParityError, Regs(2).Rx_ParityError),
            Rx_Valid       => tmrVote(Regs(0).Rx_Valid, Regs(1).Rx_Valid, Regs(2).Rx_Valid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Constants ***
    constant EntityName_c : string := "osh_intf_uart";

    -- *** Instantiation Signals ***
    signal TxStrobe  : tmr_sl_t(Tmr_g'range);
    signal RxStrobe  : tmr_sl_t(Tmr_g'range);
    signal UartRxInt : tmr_sl_t(Tmr_g'range);
    signal SyncIn    : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal SyncOut   : tmr_slv_t(Tmr_g'range)(0 downto 0);

    -- Registers that drive an instance
    signal TxSync : tmr_sl_t(Tmr_g'range);
    signal RxSync : tmr_sl_t(Tmr_g'range);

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
        report "osh_intf_uart_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -----------------------------------------------------------------------------------------------
    -- Assertions
    -----------------------------------------------------------------------------------------------
    assert BaudRate_g > 0.0
        report errorMessage(EntityName_c, "BaudRate_g must be greater than 0")
        severity error;

    assert compareNoCase(StopBits_g, "1") or compareNoCase(StopBits_g, "1.5") or compareNoCase(StopBits_g, "2")
        report errorMessage(EntityName_c, "StopBits_g must be 1, 1.5 or 2")
        severity error;

    assert compareNoCase(Parity_g, "none") or compareNoCase(Parity_g, "even") or compareNoCase(Parity_g, "odd")
        report errorMessage(EntityName_c, "Parity_g must be none, even or odd")
        severity error;

    assert BaudRate_g <= ClkFreq_g / 10.0
        report errorMessage(EntityName_c, "BaudRate_g must be <= ClkFreq_g / 10.0")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Proccess
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            -- *** hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** TX FSM ***
            -- Default Values
            v.TxSync     := '0';
            v.TxSyncLast := c.TxSync;
            v.Uart_Tx    := '1';

            -- FSM
            case c.StateTx is
                when Reset_s =>
                    v.Tx_Ready := '1';
                    v.StateTx  := Idle_s;

                when Idle_s =>
                    -- Only switch to new state if data is latched and strobe is found
                    if c.Tx_Ready = '0' and TxStrobe(copy) = '1' then
                        v.StateTx := Data_s;
                        v.TxCount := 0;
                    -- Latch Data and de-assert ready on Tx_Valid
                    elsif Tx_Valid(copy) = '1' and c.Tx_Ready = '1' then
                        v.Tx_Ready   := '0';
                        v.TxSync     := '1';
                        v.TxShiftReg := parityBit(Tx_Data(copy)) & Tx_Data(copy) & '0';
                    end if;

                when Data_s =>
                    v.Uart_Tx := c.TxShiftReg(0);
                    -- The strobe geenrator requires 2 clock cycles to sync up - ignore strobes during that time
                    if TxStrobe(copy) = '1' and (c.TxSync = '0' and c.TxSyncLast = '0') then
                        -- Switch to new state after last bit is transferred
                        if c.TxCount = transmitBits*2 - 1 then
                            v.TxCount := 0;
                            v.StateTx := Stop_s;
                        else
                            -- On every second strobe of a bit shift the register
                            if c.TxCount mod 2 = 1 then
                                v.TxShiftReg := '0' & c.TxShiftReg(c.TxShiftReg'high downto 1);
                            end if;
                            v.TxCount := c.TxCount + 1;
                        end if;
                    end if;

                when Stop_s =>
                    v.Uart_Tx := '1';
                    if TxStrobe(copy) = '1' then
                        -- Switch to idle after stop bit
                        if c.TxCount = stopStrobeCount-1 then
                            v.StateTx  := Idle_s;
                            v.Tx_Ready := '1';
                        else
                            v.TxCount := c.TxCount + 1;
                        end if;
                    end if;

                -- coverage off
                when others =>
                    v.StateTx := Reset_s; -- unreachable code, safe recovery
                -- coverage on

            end case;

            -- *** RX FSM ***
            -- Default Values
            v.RxSync   := '0';
            v.Rx_Valid := '0';

            -- FSM
            case c.StateRx is
                when Idle_s =>
                    v.Rx_ParityError := '0';
                    -- Latch Data on Start Bit
                    if UartRxInt(copy) = '0' then
                        v.RxSync  := '1';
                        v.StateRx := Start_s;
                        v.RxCount := 0;
                    end if;

                when Start_s =>
                    if RxStrobe(copy) = '1'  and c.RxSync = '0' then
                        -- Go to data reception after start bit
                        if c.RxCount = 2 then
                            v.StateRx := Data_s;
                            v.RxCount := 0;
                        -- If line is high in the center of the start-bit, assume the low-pulse to be a glitch
                        -- and regurn ot idle
                        else
                            if UartRxInt(copy) = '1' then
                                v.StateRx := Idle_s;
                            end if;
                            v.RxCount := c.RxCount + 1;
                        end if;
                    end if;

                when Data_s =>
                    if RxStrobe(copy) = '1' then
                        -- Shift register on center-bit-strobe
                        if c.RxCount mod 2 = 0 then
                            v.RxShiftReg := UartRxInt(copy) & c.RxShiftReg(DataBits_g-1 downto 1);
                        end if;
                        -- Switch to next state after last bit
                        if c.RxCount = DataBits_g*2 - 1 then
                            if compareNoCase(Parity_g, "none") then
                                v.StateRx := Stop_s;
                            else
                                v.StateRx := Parity_s;
                            end if;
                            v.RxCount := 0;
                        else
                            v.RxCount := c.RxCount + 1;
                        end if;
                    end if;

                when Parity_s =>
                    if RxStrobe(copy) = '1' then
                        -- Go to stop bit after parity bit
                        if c.RxCount = 1 then
                            v.StateRx := Stop_s;
                        else
                            v.RxCount := c.RxCount + 1;
                            -- Check parity in the center of the parity bit
                            if UartRxInt(copy) /= parityBit(c.RxShiftReg) then
                                v.Rx_ParityError := '1';
                            end if;
                        end if;
                    end if;

                when Stop_s =>
                    -- The stop bit is not checked. The state is left after half a bit-time
                    if RxStrobe(copy) = '1' then
                        v.StateRx  := Idle_s;
                        v.Rx_Valid := '1';
                    end if;

                -- coverage off
                when others =>
                    v.StateRx := Idle_s; -- unreachable code, safe recovery
                -- coverage on

            end case;

            -- *** assign signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Outputs
        -------------------------------------------------------------------------------------------
        Tx_Ready(copy)       <= r_vote(copy).Tx_Ready;
        Uart_Tx(copy)        <= r_vote(copy).Uart_Tx;
        Rx_ParityError(copy) <= r_vote(copy).Rx_ParityError;
        Rx_Data(copy)        <= r_vote(copy).RxShiftReg;
        Rx_Valid(copy)       <= r_vote(copy).Rx_Valid;

        TxSync(copy) <= r_vote(copy).TxSync;

        RxSync(copy) <= r_vote(copy).RxSync;

        SyncIn(copy)(0) <= Uart_Rx(copy);
        UartRxInt(copy) <= SyncOut(copy)(0);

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
                    -- Tx
                    r(i).StateTx    <= Reset_s;
                    r(i).Tx_Ready   <= '0';
                    r(i).TxSyncLast <= '0';
                    -- Rx
                    r(i).StateRx <= Idle_s;
                end if;
            end if;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Component Instantiations
    -----------------------------------------------------------------------------------------------
    i_strb_tx : entity work.osh_base_strobe_gen_core
        generic map (
            FreqClkHz_g      => ClkFreq_g,
            FractionalMode_g => true,
            FreqStrobeHz_g   => BaudRate_g*2.0,  -- 2x baud rate
            Tmr_g            => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Sync   => TxSync,
            Out_Valid => TxStrobe
        );

    i_strb_rx : entity work.osh_base_strobe_gen_core
        generic map (
            FreqClkHz_g      => ClkFreq_g,
            FractionalMode_g => true,
            FreqStrobeHz_g   => BaudRate_g*2.0,  -- 2x baud rate
            Tmr_g            => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Sync   => RxSync,
            Out_Valid => RxStrobe
        );

    i_sync : entity work.osh_intf_sync_core
        generic map (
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

end architecture;
