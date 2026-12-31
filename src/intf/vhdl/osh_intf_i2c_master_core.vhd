---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Copyright (c) 2025 by Alexander Ruede
-- Authors: Oliver Bruendler, Alexander Ruede
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a simple I2C-master (multi master capable)
--
-- Documentation: doc/intf/osh_intf_i2c_master.md

---------------------------------------------------------------------------------------------------
-- Package for Interface Simplification
---------------------------------------------------------------------------------------------------
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_intf_i2c_master of Open Logic.
-- Wrappers:
--   osh_intf_i2c_master              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_intf_i2c_master_dtmr         ports with suffix _0/_1/_2, distributed TMR

library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;

package osh_intf_i2c_master_pkg is

    constant I2cCmd_Start_c    : std_logic_vector(2 downto 0) := "000";
    constant I2cCmd_Stop_c     : std_logic_vector(2 downto 0) := "001";
    constant I2cCmd_RepStart_c : std_logic_vector(2 downto 0) := "010";
    constant I2cCmd_Send_c     : std_logic_vector(2 downto 0) := "011";
    constant I2cCmd_Receive_c  : std_logic_vector(2 downto 0) := "100";

end package;

library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_string.all;
    use work.osh_intf_i2c_master_pkg.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_intf_i2c_master_core is
    generic (
        ClkFrequency_g     : real;
        I2cFrequency_g     : real                  := 100.0e3;
        ClkDivBits_g       : natural               := 0;
        BusBusyTimeout_g   : real                  := 1.0e-3;
        CmdTimeout_g       : real                  := 1.0e-3;
        InternalTriState_g : boolean               := true;
        DisableAsserts_g   : boolean               := false;
        SyncStages_g       : positive range 2 to 4 := 2;
        Tmr_g              : tmr_mode_t            := TmrNone_c
    );
    port (
        -- Control Signals
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Command Interface
        Cmd_Ready      : out   tmr_sl_t(Tmr_g'range);
        Cmd_Valid      : in    tmr_sl_t(Tmr_g'range);
        Cmd_Command    : in    tmr_slv_t(Tmr_g'range)(2 downto 0);
        Cmd_Data       : in    tmr_slv_t(Tmr_g'range)(7 downto 0);
        Cmd_Ack        : in    tmr_sl_t(Tmr_g'range);
        Cmd_ClkDiv     : in    tmr_slv_t(Tmr_g'range)(ClkDivBits_g - 1 downto 0) := (others => (others => '0'));
        -- Response Interface
        Resp_Valid     : out   tmr_sl_t(Tmr_g'range);
        Resp_Command   : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        Resp_Data      : out   tmr_slv_t(Tmr_g'range)(7 downto 0);
        Resp_Ack       : out   tmr_sl_t(Tmr_g'range);
        Resp_ArbLost   : out   tmr_sl_t(Tmr_g'range);
        Resp_SeqErr    : out   tmr_sl_t(Tmr_g'range);
        -- Status Interface
        Status_BusBusy : out   tmr_sl_t(Tmr_g'range);
        Status_CmdTo   : out   tmr_sl_t(Tmr_g'range);
        -- I2c Interface with internal Tri-State
        I2c_Scl        : inout tmr_sl_t(Tmr_g'range);
        I2c_Sda        : inout tmr_sl_t(Tmr_g'range);
        -- I2c Interface with external Tri-State
        I2c_Scl_i      : in    tmr_sl_t(Tmr_g'range)                             := (others => '0');
        I2c_Scl_o      : out   tmr_sl_t(Tmr_g'range);
        I2c_Scl_t      : out   tmr_sl_t(Tmr_g'range);
        I2c_Sda_i      : in    tmr_sl_t(Tmr_g'range)                             := (others => '0');
        I2c_Sda_o      : out   tmr_sl_t(Tmr_g'range);
        I2c_Sda_t      : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_intf_i2c_master_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c         : string  := "osh_intf_i2c_master";
    constant BusyTimoutLimit_c    : integer := integer(ClkFrequency_g * BusBusyTimeout_g) - 1;
    constant QuarterPeriodLimit_c : integer := integer(ceil(ClkFrequency_g / I2cFrequency_g / 4.0)) - 1;
    constant CmdTimeoutLimit_c    : integer := integer(ClkFrequency_g * CmdTimeout_g) - 1;

    -- *** Types ***
    type Fsm_t is (
        BusIdle_s, BusBusy_s, MinIdle_s, Start1_s, Start2_s, WaitCmd_s, WaitLowCenter_s,
        Stop1_s, Stop2_s, Stop3_s, RepStart1_s, DataBit1_s, DataBit2_s, DataBit3_s, DataBit4_s, ArbitLost_s
    );

    -- *** Two Process Method ***
    type TwoProcess_r is record
        Status_BusBusy : std_logic;
        Cmd_Ready      : std_logic;
        SclLast        : std_logic;
        SdaLast        : std_logic;
        BusBusyToCnt   : unsigned(log2ceil(BusyTimoutLimit_c + 1) - 1 downto 0);
        TimeoutCmdCnt  : unsigned(log2ceil(CmdTimeoutLimit_c + 1) - 1 downto 0);
        QuartPeriodCnt : unsigned(log2ceil(QuarterPeriodLimit_c + 1) - 1 downto 0);
        QPeriodTick    : std_logic;
        ClkDivCnt      : unsigned(ClkDivBits_g - 1 downto 0);
        CmdClkDivLatch : unsigned(ClkDivBits_g - 1 downto 0);
        CmdTypeLatch   : std_logic_vector(2 downto 0);
        CmdAckLatch    : std_logic;
        Fsm            : Fsm_t;
        SclOut         : std_logic;
        SdaOut         : std_logic;
        Resp_Valid     : std_logic;
        Resp_Ack       : std_logic;
        Resp_SeqErr    : std_logic;
        Resp_Data      : std_logic_vector(7 downto 0);
        Resp_ArbLost   : std_logic;
        BitCnt         : unsigned(3 downto 0); -- 8 Data + 1 Ack = 9 = 4 bits
        ShReg          : std_logic_vector(8 downto 0);
        CmdTimeout     : std_logic;
        Status_CmdTo   : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Fsm_t) return Fsm_t is
    begin
        return Fsm_t'val(tmrVote(Fsm_t'pos(a), Fsm_t'pos(b), Fsm_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Status_BusBusy => tmrVote(Regs(0).Status_BusBusy, Regs(1).Status_BusBusy, Regs(2).Status_BusBusy),
            Cmd_Ready      => tmrVote(Regs(0).Cmd_Ready, Regs(1).Cmd_Ready, Regs(2).Cmd_Ready),
            SclLast        => tmrVote(Regs(0).SclLast, Regs(1).SclLast, Regs(2).SclLast),
            SdaLast        => tmrVote(Regs(0).SdaLast, Regs(1).SdaLast, Regs(2).SdaLast),
            BusBusyToCnt   => tmrVote(Regs(0).BusBusyToCnt, Regs(1).BusBusyToCnt, Regs(2).BusBusyToCnt),
            TimeoutCmdCnt  => tmrVote(Regs(0).TimeoutCmdCnt, Regs(1).TimeoutCmdCnt, Regs(2).TimeoutCmdCnt),
            QuartPeriodCnt => tmrVote(Regs(0).QuartPeriodCnt, Regs(1).QuartPeriodCnt, Regs(2).QuartPeriodCnt),
            QPeriodTick    => tmrVote(Regs(0).QPeriodTick, Regs(1).QPeriodTick, Regs(2).QPeriodTick),
            ClkDivCnt      => tmrVote(Regs(0).ClkDivCnt, Regs(1).ClkDivCnt, Regs(2).ClkDivCnt),
            CmdClkDivLatch => tmrVote(Regs(0).CmdClkDivLatch, Regs(1).CmdClkDivLatch, Regs(2).CmdClkDivLatch),
            CmdTypeLatch   => tmrVote(Regs(0).CmdTypeLatch, Regs(1).CmdTypeLatch, Regs(2).CmdTypeLatch),
            CmdAckLatch    => tmrVote(Regs(0).CmdAckLatch, Regs(1).CmdAckLatch, Regs(2).CmdAckLatch),
            Fsm            => tmrVote(Regs(0).Fsm, Regs(1).Fsm, Regs(2).Fsm),
            SclOut         => tmrVote(Regs(0).SclOut, Regs(1).SclOut, Regs(2).SclOut),
            SdaOut         => tmrVote(Regs(0).SdaOut, Regs(1).SdaOut, Regs(2).SdaOut),
            Resp_Valid     => tmrVote(Regs(0).Resp_Valid, Regs(1).Resp_Valid, Regs(2).Resp_Valid),
            Resp_Ack       => tmrVote(Regs(0).Resp_Ack, Regs(1).Resp_Ack, Regs(2).Resp_Ack),
            Resp_SeqErr    => tmrVote(Regs(0).Resp_SeqErr, Regs(1).Resp_SeqErr, Regs(2).Resp_SeqErr),
            Resp_Data      => tmrVote(Regs(0).Resp_Data, Regs(1).Resp_Data, Regs(2).Resp_Data),
            Resp_ArbLost   => tmrVote(Regs(0).Resp_ArbLost, Regs(1).Resp_ArbLost, Regs(2).Resp_ArbLost),
            BitCnt         => tmrVote(Regs(0).BitCnt, Regs(1).BitCnt, Regs(2).BitCnt),
            ShReg          => tmrVote(Regs(0).ShReg, Regs(1).ShReg, Regs(2).ShReg),
            CmdTimeout     => tmrVote(Regs(0).CmdTimeout, Regs(1).CmdTimeout, Regs(2).CmdTimeout),
            Status_CmdTo   => tmrVote(Regs(0).Status_CmdTo, Regs(1).Status_CmdTo, Regs(2).Status_CmdTo)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Required to Fix Vivado 2018.2 Synthesis Bug! Is fixed in Vivado 2019.1 according to Xilinx.
    attribute dont_touch of r : signal is DontTouch_SuppressChanges_c;

    -- Tri-state buffer muxing
    signal I2cScl_Input : tmr_sl_t(Tmr_g'range);
    signal I2cSda_Input : tmr_sl_t(Tmr_g'range);
    signal I2cScl_Sync  : tmr_sl_t(Tmr_g'range);
    signal I2cSda_Sync  : tmr_sl_t(Tmr_g'range);
    signal SyncIn       : tmr_slv_t(Tmr_g'range)(1 downto 0);
    signal SyncOut      : tmr_slv_t(Tmr_g'range)(1 downto 0);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r_vote, r_next : signal is Keep_c;
    attribute preserve of r                : signal is Keep_c;
    attribute dont_merge of r              : signal is Keep_c;
    attribute syn_preserve of r            : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next   : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_intf_i2c_master_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
            variable c, v                  : TwoProcess_r;
            variable SdaRe_v, SdaFe_v      : std_logic;
            variable I2cStart_v, I2cStop_v : std_logic;
        begin
            -- *** hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Edge Detection ***
            -- SclRe_v   := not r.SclLast and I2cScl_Sync;
            -- SclFe_v   := r.SclLast and not I2cScl_Sync;
            SdaRe_v   := not c.SdaLast and I2cSda_Sync(copy);
            SdaFe_v   := c.SdaLast and not I2cSda_Sync(copy);
            v.SclLast := I2cScl_Sync(copy);
            v.SdaLast := I2cSda_Sync(copy);

            -- *** Start/Stop Detection ***
            I2cStart_v := c.SclLast and I2cScl_Sync(copy) and SdaFe_v;
            I2cStop_v  := c.SclLast and I2cScl_Sync(copy) and SdaRe_v;

            -- *** Quarter Period Counter ***
            -- The FSM may overwrite the counter in some cases!
            v.QPeriodTick := '0';
            if (c.Fsm = BusIdle_s) or (c.Fsm = BusBusy_s) then
                v.QuartPeriodCnt := (others => '0');
                v.ClkDivCnt      := to_unsigned(1, ClkDivBits_g);
            elsif c.ClkDivCnt >= c.CmdClkDivLatch or ClkDivBits_g = 0 then
                v.ClkDivCnt := to_unsigned(1, ClkDivBits_g);
                if c.QuartPeriodCnt = QuarterPeriodLimit_c then
                    v.QuartPeriodCnt := (others => '0');
                    v.QPeriodTick    := '1';
                else
                    v.QuartPeriodCnt := c.QuartPeriodCnt + 1;
                end if;
            else
                v.ClkDivCnt := c.ClkDivCnt + 1;
            end if;

            -- *** Command Timeout Detection ***
            if c.Fsm = WaitCmd_s then
                -- Timeout
                if c.TimeoutCmdCnt = CmdTimeoutLimit_c then
                    v.CmdTimeout := '1';
                -- Count
                else
                    v.TimeoutCmdCnt := c.TimeoutCmdCnt + 1;
                end if;
            -- In all states except waiting for command, reset the timer
            else
                v.TimeoutCmdCnt := (others => '0');
            end if;

            -- *** Latch Command ***
            if (c.Cmd_Ready = '1') and (Cmd_Valid(copy) = '1') then
                v.CmdTypeLatch := Cmd_Command(copy);
                v.CmdAckLatch  := Cmd_Ack(copy);
            end if;

            -- *** Default Values ***
            v.Resp_Valid   := '0';
            v.Resp_Ack     := not c.ShReg(0);
            v.Resp_Data    := c.ShReg(8 downto 1);
            v.Resp_SeqErr  := '0';
            v.Resp_ArbLost := '0';
            v.Status_CmdTo := '0';
            v.Cmd_Ready    := '0';

            -- *** FSM ***
            case c.Fsm is

                -- Bus Idle
                when BusIdle_s =>
                    -- Default Outputs
                    v.Cmd_Ready    := '1';
                    v.BusBusyToCnt := (others => '0');
                    v.SclOut       := '1';
                    v.SdaOut       := '1';
                    v.CmdTimeout   := '0';

                    -- Detect Bus Busy by Start Command
                    if (c.Cmd_Ready = '1') and (Cmd_Valid(copy) = '1') then
                        -- Everyting else than START commands is ignored and an error is printed in this case (p_check)
                        v.CmdTypeLatch := Cmd_Command(copy);
                        if Cmd_Command(copy) = I2cCmd_Start_c then
                            v.Fsm       := Start1_s;
                            v.Cmd_Ready := '0';
                            -- Sample the clock division value
                            if ClkDivBits_g > 0 and Cmd_ClkDiv(copy) /= zerosVector(Cmd_ClkDiv(copy)'length) then
                                v.CmdClkDivLatch := unsigned(Cmd_ClkDiv(copy));
                            else
                                v.CmdClkDivLatch := to_unsigned(1, ClkDivBits_g);
                            end if;
                        else
                            v.Resp_Valid  := '1';
                            v.Resp_SeqErr := '1';
                        end if;
                    -- Detect Busy from other master
                    elsif (I2cScl_Sync(copy) = '0') or (I2cStart_v = '1') then
                        v.Fsm       := BusBusy_s;
                        v.Cmd_Ready := '0';
                    end if;

                -- Bus Busy by other master
                when BusBusy_s =>
                    -- Bus released
                    if I2cStop_v = '1' then
                        v.Fsm := MinIdle_s;
                    end if;
                    -- Timeout Handling
                    if I2cScl_Sync(copy) = '0' then
                        v.BusBusyToCnt := (others => '0');
                    elsif c.BusBusyToCnt = BusyTimoutLimit_c then
                        v.Fsm := BusIdle_s;
                    else
                        v.BusBusyToCnt := c.BusBusyToCnt + 1;
                    end if;

                    v.SclOut := '1';
                    v.SdaOut := '1';

                -- Ensure that SDA stays low for at least half a clock period after the bus was released
                when MinIdle_s =>
                    if c.QPeriodTick = '1' then
                        v.Fsm := BusIdle_s;
                    end if;

                    v.SclOut := '1';
                    v.SdaOut := '1';

                -- Start Condition
                -----------------------------------------------------------------------------------
                -- State    BusBusy_s   Start1_s   Start2_s   WaitCmd_s
                -- __________________________________
                -- Scl ...                                  |___________ ...
                -- _______________________
                -- SDA ...                       |______________________ ...
                when Start1_s =>
                    if c.QPeriodTick = '1' then
                        v.Fsm := Start2_s;
                    end if;

                    -- Handle Clock Stretching in case of a repeated start (slave keeps SCL low)
                    if I2cScl_Sync(copy) = '0' and c.CmdTypeLatch = I2cCmd_RepStart_c then
                        v.QuartPeriodCnt := (others => '0');
                        v.ClkDivCnt      := to_unsigned(1, ClkDivBits_g);
                    end if;

                    -- Handle Arbitration (other master transmits start condition first)
                    if I2cSda_Sync(copy) = '0' then
                        v.Fsm := ArbitLost_s;
                    end if;

                    v.SclOut := '1';
                    v.SdaOut := '1';

                when Start2_s =>
                    if c.QPeriodTick = '1' then
                        v.Fsm        := WaitCmd_s;
                        v.Resp_Valid := '1';
                    end if;
                    v.SclOut := '1';
                    v.SdaOut := '0';

                -- Wait for user command (in first half of SCL low phase)

                when WaitCmd_s =>
                    -- Default Outputs
                    v.Cmd_Ready := '1';
                    v.SclOut    := '0';

                    -- All commands except START are allowed, START commands are ignored
                    if (c.Cmd_Ready = '1') and (Cmd_Valid(copy) = '1') then
                        -- START commands are ignored and an error is printed in this case (p_check)
                        if (Cmd_Command(copy) = I2cCmd_Stop_c) or (Cmd_Command(copy) = I2cCmd_RepStart_c) or
                           (Cmd_Command(copy) = I2cCmd_Send_c) or (Cmd_Command(copy) = I2cCmd_Receive_c) then
                            v.Fsm       := WaitLowCenter_s;
                            v.Cmd_Ready := '0';
                        else
                            v.Resp_Valid  := '1';
                            v.Resp_SeqErr := '1';
                        end if;
                        -- Latch data (used for SEND)
                        v.ShReg := Cmd_Data(copy) & '0';
                    -- Command timeout - In this case send a STOP to free the bus
                    elsif c.CmdTimeout = '1' then
                        v.Fsm          := WaitLowCenter_s;
                        v.Cmd_Ready    := '0';
                        v.Status_CmdTo := '1';
                    end if;

                -- Wait for center of SCL low phase (after user command arrived)
                when WaitLowCenter_s =>
                    -- State Handling
                    v.SclOut := '0';
                    v.BitCnt := (others => '0');

                    -- Switch to commands
                    if c.QPeriodTick = '1' then
                        -- In timeout case, send a STOP to free the bus
                        if c.CmdTimeout = '1' then
                            v.Fsm := Stop1_s;
                        -- Else, go to requested command
                        else

                            case c.CmdTypeLatch is
                                when I2cCmd_Stop_c => v.Fsm := Stop1_s;
                                when I2cCmd_RepStart_c => v.Fsm := RepStart1_s;
                                when I2cCmd_Send_c => v.Fsm := DataBit1_s;
                                when I2cCmd_Receive_c => v.Fsm := DataBit1_s;
                                -- coverage off
                                when others => v.Fsm := BusIdle_s; -- unreachable code, safe recovery
                                -- coverage on
                            end case;

                        end if;
                    end if;

                -- Repeated Start Condition
                -----------------------------------------------------------------------------------
                -- State       RepStart1_s   Start1_s   Start2_s   WaitCmd_s
                -- _____________________
                -- Scl ..._________________|                     |___________ ...
                -- __________________________
                -- SDA ...XXX                          |_____________________ ...
                -- States after RepStart1_s are shared with normal start condition

                when RepStart1_s =>
                    if c.QPeriodTick = '1' then
                        -- The rest of the sequence is same as for START
                        v.Fsm := Start1_s;

                        -- Handle Arbitration other master prvents repeating start by transmitting 0
                        if I2cSda_Sync(copy) = '0' then
                            v.Fsm := ArbitLost_s;
                        end if;
                    end if;
                    v.SclOut := '0';
                    v.SdaOut := '1';

                -- Data Bit
                -----------------------------------------------------------------------------------
                -- State  DataBit1_s   DataBit2_s   DataBit3_s   WaitCmd_s / DataBit4_s
                -- _________________________
                -- Scl ...___________|                         |___________ ...
                -- -- SDA ...XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX
                -- The DataBit1_s is the second half of the SCL low period. So the
                -- SDA Line is set at the beginning of DataBit1_s. After the SCL high period
                -- of the last bit, the state is changed to WaitCmd_s. Otherwise the first half of the SCL low
                -- period is executed (DataBit4_s) before the next bit starts (DataBit1_s)

                when DataBit1_s =>
                    if c.QPeriodTick = '1' then
                        v.Fsm := DataBit2_s;
                    end if;
                    v.SclOut := '0';

                    -- Send Operation
                    if c.CmdTypeLatch = I2cCmd_Send_c then
                        -- For Ack, receive data
                        if c.BitCnt = 8 then
                            v.SdaOut := '1';
                        -- .. else send data
                        else
                            v.SdaOut := c.ShReg(8);
                        end if;
                    -- Receive Operatiom
                    else
                        -- Ack Handling
                        if c.BitCnt = 8 then
                            if c.CmdAckLatch = '1' then
                                v.SdaOut := '0';
                            else
                                v.SdaOut := '1';
                            end if;
                        -- .. else tri-state for receiving
                        else
                            v.SdaOut := '1';
                        end if;
                    end if;

                when DataBit2_s =>
                    if c.QPeriodTick = '1' then
                        v.Fsm := DataBit3_s;
                        -- Shift register in the middle of the CLK pulse
                        v.ShReg := c.ShReg(7 downto 0) & I2cSda_Sync(copy);
                    end if;
                    v.SclOut := '1';

                    -- Handle Clock Stretching (slave keeps SCL low)
                    if I2cScl_Sync(copy) = '0' then
                        v.QuartPeriodCnt := (others => '0');
                        v.ClkDivCnt      := to_unsigned(1, ClkDivBits_g);
                    end if;

                    -- Handle Arbitration for Sending (only databits, not ack)
                    if (c.CmdTypeLatch = I2cCmd_Send_c) and (c.BitCnt /= 8) then
                        if I2cSda_Sync(copy) /= c.SdaOut then
                            v.Fsm := ArbitLost_s;
                        end if;
                    -- Receiving does not need arbitration since slave addresses are unique
                    end if;

                when DataBit3_s =>
                    if c.QPeriodTick = '1' then
                        -- Command Done after 9 bits (8 Data + 1 Ack)
                        if c.BitCnt = 8 then
                            v.Fsm        := WaitCmd_s;
                            v.Resp_Valid := '1';
                        -- Else goto next bit
                        else
                            v.Fsm := DataBit4_s;
                        end if;
                    end if;
                    v.SclOut := '1';

                    -- Handle Arbitration for Sending (only databits, not ack)
                    if (c.CmdTypeLatch = I2cCmd_Send_c) and (c.BitCnt /= 8) then
                        if I2cSda_Sync(copy) /= c.SdaOut then
                            v.Fsm := ArbitLost_s;
                        end if;
                    -- Receiving does not need arbitration since slave addresses are unique
                    end if;

                when DataBit4_s =>
                    if c.QPeriodTick = '1' then
                        v.Fsm    := DataBit1_s;
                        v.BitCnt := c.BitCnt + 1;
                    end if;
                    v.SclOut := '0';

                -- Stop Condition
                -----------------------------------------------------------------------------------
                -- State   WaitCmd_s   Stop1_s   Stop2_s   Stop3_s   BusIdle_s
                -- _____________________
                -- Scl ..._____________________|                     |__________ ...
                -- _____________________
                -- SDA ...XXXXXXXXXXXX____________________|                      ...

                when Stop1_s =>
                    if c.QPeriodTick = '1' then
                        v.Fsm := Stop2_s;
                    end if;
                    v.SclOut := '0';
                    v.SdaOut := '0';

                when Stop2_s =>
                    if c.QPeriodTick = '1' then
                        v.Fsm := Stop3_s;
                    end if;
                    v.SclOut := '1';
                    v.SdaOut := '0';

                    -- Handle Clock Stretching (slave keeps SCL low)
                    if I2cScl_Sync(copy) = '0' then
                        v.QuartPeriodCnt := (others => '0');
                        v.ClkDivCnt      := to_unsigned(1, ClkDivBits_g);
                    end if;

                when Stop3_s =>
                    if c.QPeriodTick = '1' then
                        -- Handle Arbitration
                        if I2cSda_Sync(copy) = '0' then
                            v.Fsm := ArbitLost_s;
                        -- Else the STOP was successful
                        else
                            v.Fsm := BusIdle_s;
                            -- Send response only if the stop was not generated by a timeout
                            if c.CmdTimeout = '0' then
                                v.Resp_Valid := '1';
                            end if;
                        end if;
                    end if;
                    v.SclOut := '1';
                    v.SdaOut := '1';

                -- Send Response in case the arbitration was lost
                when ArbitLost_s =>
                    v.Fsm          := BusBusy_s;
                    v.Resp_Valid   := '1';
                    v.Resp_Ack     := '0';
                    v.Resp_ArbLost := '1';
                    v.SclOut       := '1';
                    v.SdaOut       := '1';

                -- coverage off
                when others => v.Fsm := BusIdle_s; -- unreachable code, safe recovery
                -- coverage on
            end case;

            -- *** Bus Busy ***
            if c.Fsm = BusIdle_s then
                v.Status_BusBusy := '0';
            else
                v.Status_BusBusy := '1';
            end if;

            -- *** assign signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Outputs
        -------------------------------------------------------------------------------------------
        Status_BusBusy(copy) <= r_vote(copy).Status_BusBusy;
        Cmd_Ready(copy)      <= r_vote(copy).Cmd_Ready;
        Resp_Valid(copy)     <= r_vote(copy).Resp_Valid;
        Resp_Command(copy)   <= r_vote(copy).CmdTypeLatch;
        Resp_ArbLost(copy)   <= r_vote(copy).Resp_ArbLost;
        Resp_Ack(copy)       <= r_vote(copy).Resp_Ack;
        Resp_Data(copy)      <= r_vote(copy).Resp_Data;
        Resp_SeqErr(copy)    <= r_vote(copy).Resp_SeqErr;
        Status_CmdTo(copy)   <= r_vote(copy).Status_CmdTo;

        -- Internal Tri-State buffers
        g_int_tristate : if InternalTriState_g generate
            I2c_Scl(copy)   <= 'Z' when r_vote(copy).SclOut = '1' else '0';
            I2c_Sda(copy)   <= 'Z' when r_vote(copy).SdaOut = '1' else '0';
            I2c_Scl_o(copy) <= '0';
            I2c_Sda_o(copy) <= '0';
            I2c_Scl_t(copy) <= '1';
            I2c_Sda_t(copy) <= '1';
        end generate;

        -- External Tri-State buffers
        g_ext_tristatte : if not InternalTriState_g generate
            I2c_Scl_o(copy) <= r_vote(copy).SclOut;
            I2c_Sda_o(copy) <= r_vote(copy).SdaOut;
            I2c_Scl_t(copy) <= r_vote(copy).SclOut;
            I2c_Sda_t(copy) <= r_vote(copy).SdaOut;
            I2c_Scl(copy)   <= '0';
            I2c_Sda(copy)   <= '0';
        end generate;

        -------------------------------------------------------------------------------------------
        -- Command Checks (simulation only)
        -------------------------------------------------------------------------------------------
        -- The commands are checked when they are accepted at the clock edge: in p_comb the checks would also see a
        -- command and its valid that settle in different delta cycles
        -- synthesis translate_off
        p_check : process (Clk) is
        begin
            if rising_edge(Clk) then
                if (r_vote(copy).Cmd_Ready = '1') and (Cmd_Valid(copy) = '1') and (not DisableAsserts_g) then
                    if r_vote(copy).Fsm = BusIdle_s then
                        assert Cmd_Command(copy) = I2cCmd_Start_c
                            report errorMessage(EntityName_c, "In idle state, only I2cCmd_Start_c commands are allowed!")
                            severity error;
                    elsif r_vote(copy).Fsm = WaitCmd_s then
                        assert (Cmd_Command(copy) = I2cCmd_Stop_c) or (Cmd_Command(copy) = I2cCmd_RepStart_c) or
                               (Cmd_Command(copy) = I2cCmd_Send_c) or (Cmd_Command(copy) = I2cCmd_Receive_c)
                            report errorMessage(EntityName_c, "In WaitCmd_s state, I2cCmd_Start_c commands are not allowed!")
                            severity error;
                    end if;
                end if;
            end if;
        end process;

        -- synthesis translate_on

        -------------------------------------------------------------------------------------------
        -- Component Instantiations
        -------------------------------------------------------------------------------------------
        I2cScl_Input(copy) <= to01X(I2c_Scl(copy)) when InternalTriState_g else I2c_Scl_i(copy);
        I2cSda_Input(copy) <= to01X(I2c_Sda(copy)) when InternalTriState_g else I2c_Sda_i(copy);

        SyncIn(copy)      <= I2cSda_Input(copy) & I2cScl_Input(copy);
        I2cScl_Sync(copy) <= SyncOut(copy)(0);
        I2cSda_Sync(copy) <= SyncOut(copy)(1);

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
                    r(i).Status_BusBusy <= '0';
                    r(i).Cmd_Ready      <= '0';
                    r(i).SclLast        <= '1';
                    r(i).SdaLast        <= '1';
                    r(i).BusBusyToCnt   <= (others => '0');
                    r(i).Fsm            <= BusIdle_s;
                    r(i).SclOut         <= '1';
                    r(i).SdaOut         <= '1';
                    r(i).Resp_Valid     <= '0';
                end if;
            end if;
        end process;

    end generate;

    i_sync : entity work.osh_intf_sync_core
        generic map (
            Width_g      => 2,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            Clk       => Clk,
            DataAsync => SyncIn,
            DataSync  => SyncOut
        );

end architecture;
