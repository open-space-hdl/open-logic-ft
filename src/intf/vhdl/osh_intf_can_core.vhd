---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- CAN 2.0B protocol controller (standard and extended frames, error handling, fault confinement and
-- bit timing). Frames are sent and received as one beat each; the CAN bus is connected through a
-- transceiver (Can_Tx/Can_Rx, '1' = recessive).
--
-- Documentation: doc/intf/osh_intf_can.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_intf_can of Open Logic.
-- Wrappers:
--   osh_intf_can                     plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_intf_can_dtmr                ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_intf_can_core is
    generic (
        SyncStages_g  : positive range 2 to 4 := 2;
        AutoRecover_g : boolean               := true;
        Tmr_g         : tmr_mode_t            := TmrNone_c
    );
    port (
        -- Control Signals
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Configuration (static while Cfg_Enable = '1')
        Cfg_Enable     : in    tmr_sl_t(Tmr_g'range)               := (others => '1');
        Cfg_Prescaler  : in    tmr_slv_t(Tmr_g'range)(9 downto 0);
        Cfg_Tseg1      : in    tmr_slv_t(Tmr_g'range)(4 downto 0);
        Cfg_Tseg2      : in    tmr_slv_t(Tmr_g'range)(3 downto 0);
        Cfg_Sjw        : in    tmr_slv_t(Tmr_g'range)(2 downto 0);
        Cfg_ListenOnly : in    tmr_sl_t(Tmr_g'range)               := (others => '0');
        Cfg_Loopback   : in    tmr_sl_t(Tmr_g'range)               := (others => '0');
        -- Control
        Ctrl_Recover   : in    tmr_sl_t(Tmr_g'range)               := (others => '0');
        -- Transmit Frame
        Tx_Valid       : in    tmr_sl_t(Tmr_g'range)               := (others => '0');
        Tx_Ready       : out   tmr_sl_t(Tmr_g'range);
        Tx_Id          : in    tmr_slv_t(Tmr_g'range)(28 downto 0) := (others => (others => '0'));
        Tx_Ide         : in    tmr_sl_t(Tmr_g'range)               := (others => '0');
        Tx_Rtr         : in    tmr_sl_t(Tmr_g'range)               := (others => '0');
        Tx_Dlc         : in    tmr_slv_t(Tmr_g'range)(3 downto 0)  := (others => (others => '0'));
        Tx_Data        : in    tmr_slv_t(Tmr_g'range)(63 downto 0) := (others => (others => '0'));
        Tx_Abort       : in    tmr_sl_t(Tmr_g'range)               := (others => '0');
        Tx_Done        : out   tmr_sl_t(Tmr_g'range);
        Tx_Aborted     : out   tmr_sl_t(Tmr_g'range);
        Tx_ArbLost     : out   tmr_sl_t(Tmr_g'range);
        -- Receive Frame
        Rx_Valid       : out   tmr_sl_t(Tmr_g'range);
        Rx_Id          : out   tmr_slv_t(Tmr_g'range)(28 downto 0);
        Rx_Ide         : out   tmr_sl_t(Tmr_g'range);
        Rx_Rtr         : out   tmr_sl_t(Tmr_g'range);
        Rx_Dlc         : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        Rx_Data        : out   tmr_slv_t(Tmr_g'range)(63 downto 0);
        -- Status
        Stat_Tec       : out   tmr_slv_t(Tmr_g'range)(8 downto 0);
        Stat_Rec       : out   tmr_slv_t(Tmr_g'range)(7 downto 0);
        Stat_State     : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        Stat_BusIdle   : out   tmr_sl_t(Tmr_g'range);
        -- Error Events
        Err_Bit        : out   tmr_sl_t(Tmr_g'range);
        Err_Stuff      : out   tmr_sl_t(Tmr_g'range);
        Err_Crc        : out   tmr_sl_t(Tmr_g'range);
        Err_Form       : out   tmr_sl_t(Tmr_g'range);
        Err_Ack        : out   tmr_sl_t(Tmr_g'range);
        -- CAN Interface
        Can_Tx         : out   tmr_sl_t(Tmr_g'range);
        Can_Rx         : in    tmr_sl_t(Tmr_g'range)               := (others => '1')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_intf_can_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant CrcPolynomial_c : std_logic_vector(14 downto 0) := "100010110011001"; -- 0x4599
    constant Dominant_c      : std_logic                     := '0';
    constant Recessive_c     : std_logic                     := '1';

    -- *** Types ***
    -- Field of the bit on the bus (the bit sampled at the next sample point)
    type Fsm_t is (
        Integrating_s, Idle_s, Id_s, SrrRtr_s, Ide_s, IdExt_s, RtrExt_s, R1_s, R0_s, Dlc_s, Data_s, Crc_s,
        CrcDel_s, AckSlot_s, AckDel_s, Eof_s, Intermission_s, Suspend_s, ErrFlag_s, OvlFlag_s, DelimWait_s,
        Delim_s, BusOff_s
    );

    type TwoProcess_r is record
        -- Bit timing
        PrescCnt    : unsigned(9 downto 0);
        TqCnt       : unsigned(5 downto 0);
        Lengthen    : unsigned(2 downto 0);
        Shorten     : unsigned(2 downto 0);
        SyncDone    : std_logic;
        RxPrev      : std_logic;
        LastSample  : std_logic;
        CanTxInt    : std_logic;
        CanTx       : std_logic;
        -- Bit stream
        Fsm         : Fsm_t;
        BitCnt      : unsigned(5 downto 0);
        TxBit       : std_logic;
        Monitor     : std_logic;
        InArb       : std_logic;
        StuffNext   : std_logic;
        StuffCnt    : unsigned(2 downto 0);
        StuffLast   : std_logic;
        Crc         : std_logic_vector(14 downto 0);
        CrcErr      : std_logic;
        IsTx        : std_logic;
        DataBits    : unsigned(6 downto 0);
        -- Receive frame
        RxIdBase    : std_logic_vector(10 downto 0);
        RxIdExt     : std_logic_vector(17 downto 0);
        RxSrrRtr    : std_logic;
        RxIde       : std_logic;
        RxRtr       : std_logic;
        RxDlc       : std_logic_vector(3 downto 0);
        RxData      : std_logic_vector(63 downto 0);
        -- Transmit frame
        TxPending   : std_logic;
        TxAbortReq  : std_logic;
        TxId        : std_logic_vector(28 downto 0);
        TxIde       : std_logic;
        TxRtr       : std_logic;
        TxDlc       : std_logic_vector(3 downto 0);
        TxData      : std_logic_vector(63 downto 0);
        -- Error and overload flags
        FlagActive  : std_logic;
        FlagIsError : std_logic;
        EqCnt       : unsigned(2 downto 0);
        EqVal       : std_logic;
        DomCnt      : unsigned(2 downto 0);
        FirstAfter  : std_logic;
        AckErrPass  : std_logic;
        -- Fault confinement
        Tec         : unsigned(8 downto 0);
        Rec         : unsigned(7 downto 0);
        BusOff      : std_logic;
        RecessCnt   : unsigned(3 downto 0);
        SeqCnt      : unsigned(7 downto 0);
        RecoverReq  : std_logic;
        -- Output events
        RxValid     : std_logic;
        TxDone      : std_logic;
        TxAborted   : std_logic;
        TxArbLost   : std_logic;
        ErrBit      : std_logic;
        ErrStuff    : std_logic;
        ErrCrc      : std_logic;
        ErrForm     : std_logic;
        ErrAck      : std_logic;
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
            PrescCnt    => tmrVote(Regs(0).PrescCnt, Regs(1).PrescCnt, Regs(2).PrescCnt),
            TqCnt       => tmrVote(Regs(0).TqCnt, Regs(1).TqCnt, Regs(2).TqCnt),
            Lengthen    => tmrVote(Regs(0).Lengthen, Regs(1).Lengthen, Regs(2).Lengthen),
            Shorten     => tmrVote(Regs(0).Shorten, Regs(1).Shorten, Regs(2).Shorten),
            SyncDone    => tmrVote(Regs(0).SyncDone, Regs(1).SyncDone, Regs(2).SyncDone),
            RxPrev      => tmrVote(Regs(0).RxPrev, Regs(1).RxPrev, Regs(2).RxPrev),
            LastSample  => tmrVote(Regs(0).LastSample, Regs(1).LastSample, Regs(2).LastSample),
            CanTxInt    => tmrVote(Regs(0).CanTxInt, Regs(1).CanTxInt, Regs(2).CanTxInt),
            CanTx       => tmrVote(Regs(0).CanTx, Regs(1).CanTx, Regs(2).CanTx),
            Fsm         => tmrVote(Regs(0).Fsm, Regs(1).Fsm, Regs(2).Fsm),
            BitCnt      => tmrVote(Regs(0).BitCnt, Regs(1).BitCnt, Regs(2).BitCnt),
            TxBit       => tmrVote(Regs(0).TxBit, Regs(1).TxBit, Regs(2).TxBit),
            Monitor     => tmrVote(Regs(0).Monitor, Regs(1).Monitor, Regs(2).Monitor),
            InArb       => tmrVote(Regs(0).InArb, Regs(1).InArb, Regs(2).InArb),
            StuffNext   => tmrVote(Regs(0).StuffNext, Regs(1).StuffNext, Regs(2).StuffNext),
            StuffCnt    => tmrVote(Regs(0).StuffCnt, Regs(1).StuffCnt, Regs(2).StuffCnt),
            StuffLast   => tmrVote(Regs(0).StuffLast, Regs(1).StuffLast, Regs(2).StuffLast),
            Crc         => tmrVote(Regs(0).Crc, Regs(1).Crc, Regs(2).Crc),
            CrcErr      => tmrVote(Regs(0).CrcErr, Regs(1).CrcErr, Regs(2).CrcErr),
            IsTx        => tmrVote(Regs(0).IsTx, Regs(1).IsTx, Regs(2).IsTx),
            DataBits    => tmrVote(Regs(0).DataBits, Regs(1).DataBits, Regs(2).DataBits),
            RxIdBase    => tmrVote(Regs(0).RxIdBase, Regs(1).RxIdBase, Regs(2).RxIdBase),
            RxIdExt     => tmrVote(Regs(0).RxIdExt, Regs(1).RxIdExt, Regs(2).RxIdExt),
            RxSrrRtr    => tmrVote(Regs(0).RxSrrRtr, Regs(1).RxSrrRtr, Regs(2).RxSrrRtr),
            RxIde       => tmrVote(Regs(0).RxIde, Regs(1).RxIde, Regs(2).RxIde),
            RxRtr       => tmrVote(Regs(0).RxRtr, Regs(1).RxRtr, Regs(2).RxRtr),
            RxDlc       => tmrVote(Regs(0).RxDlc, Regs(1).RxDlc, Regs(2).RxDlc),
            RxData      => tmrVote(Regs(0).RxData, Regs(1).RxData, Regs(2).RxData),
            TxPending   => tmrVote(Regs(0).TxPending, Regs(1).TxPending, Regs(2).TxPending),
            TxAbortReq  => tmrVote(Regs(0).TxAbortReq, Regs(1).TxAbortReq, Regs(2).TxAbortReq),
            TxId        => tmrVote(Regs(0).TxId, Regs(1).TxId, Regs(2).TxId),
            TxIde       => tmrVote(Regs(0).TxIde, Regs(1).TxIde, Regs(2).TxIde),
            TxRtr       => tmrVote(Regs(0).TxRtr, Regs(1).TxRtr, Regs(2).TxRtr),
            TxDlc       => tmrVote(Regs(0).TxDlc, Regs(1).TxDlc, Regs(2).TxDlc),
            TxData      => tmrVote(Regs(0).TxData, Regs(1).TxData, Regs(2).TxData),
            FlagActive  => tmrVote(Regs(0).FlagActive, Regs(1).FlagActive, Regs(2).FlagActive),
            FlagIsError => tmrVote(Regs(0).FlagIsError, Regs(1).FlagIsError, Regs(2).FlagIsError),
            EqCnt       => tmrVote(Regs(0).EqCnt, Regs(1).EqCnt, Regs(2).EqCnt),
            EqVal       => tmrVote(Regs(0).EqVal, Regs(1).EqVal, Regs(2).EqVal),
            DomCnt      => tmrVote(Regs(0).DomCnt, Regs(1).DomCnt, Regs(2).DomCnt),
            FirstAfter  => tmrVote(Regs(0).FirstAfter, Regs(1).FirstAfter, Regs(2).FirstAfter),
            AckErrPass  => tmrVote(Regs(0).AckErrPass, Regs(1).AckErrPass, Regs(2).AckErrPass),
            Tec         => tmrVote(Regs(0).Tec, Regs(1).Tec, Regs(2).Tec),
            Rec         => tmrVote(Regs(0).Rec, Regs(1).Rec, Regs(2).Rec),
            BusOff      => tmrVote(Regs(0).BusOff, Regs(1).BusOff, Regs(2).BusOff),
            RecessCnt   => tmrVote(Regs(0).RecessCnt, Regs(1).RecessCnt, Regs(2).RecessCnt),
            SeqCnt      => tmrVote(Regs(0).SeqCnt, Regs(1).SeqCnt, Regs(2).SeqCnt),
            RecoverReq  => tmrVote(Regs(0).RecoverReq, Regs(1).RecoverReq, Regs(2).RecoverReq),
            RxValid     => tmrVote(Regs(0).RxValid, Regs(1).RxValid, Regs(2).RxValid),
            TxDone      => tmrVote(Regs(0).TxDone, Regs(1).TxDone, Regs(2).TxDone),
            TxAborted   => tmrVote(Regs(0).TxAborted, Regs(1).TxAborted, Regs(2).TxAborted),
            TxArbLost   => tmrVote(Regs(0).TxArbLost, Regs(1).TxArbLost, Regs(2).TxArbLost),
            ErrBit      => tmrVote(Regs(0).ErrBit, Regs(1).ErrBit, Regs(2).ErrBit),
            ErrStuff    => tmrVote(Regs(0).ErrStuff, Regs(1).ErrStuff, Regs(2).ErrStuff),
            ErrCrc      => tmrVote(Regs(0).ErrCrc, Regs(1).ErrCrc, Regs(2).ErrCrc),
            ErrForm     => tmrVote(Regs(0).ErrForm, Regs(1).ErrForm, Regs(2).ErrForm),
            ErrAck      => tmrVote(Regs(0).ErrAck, Regs(1).ErrAck, Regs(2).ErrAck)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    signal RxSync  : tmr_sl_t(Tmr_g'range);
    signal SyncIn  : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal SyncOut : tmr_slv_t(Tmr_g'range)(0 downto 0);

    -- *** Helpers ***
    function isPassive (v : TwoProcess_r) return boolean is
    begin
        return v.Tec >= 128 or v.Rec >= 128;
    end function;

    function isFrameField (f : Fsm_t) return boolean is
    begin

        case f is
            when Id_s | SrrRtr_s | Ide_s | IdExt_s | RtrExt_s | R1_s | R0_s | Dlc_s | Data_s | Crc_s |
                 CrcDel_s | AckSlot_s | AckDel_s | Eof_s => return true;
            when others => return false;
        end case;

    end function;

    -- Error counter increments (saturating), not applied in listen-only mode
    procedure incCounters (
        variable v : inout TwoProcess_r;
        TecInc     : in natural;
        RecInc     : in natural;
        ListenOnly : in std_logic) is
    begin
        if ListenOnly = '0' then
            if to_integer(v.Tec) + TecInc > 511 then
                v.Tec := (others => '1');
            else
                v.Tec := v.Tec + TecInc;
            end if;
            if to_integer(v.Rec) + RecInc > 255 then
                v.Rec := (others => '1');
            else
                v.Rec := v.Rec + RecInc;
            end if;
        end if;
    end procedure;

    -- Start of an error flag at the next bit (the flag type follows the state before the increments)
    procedure startErrorFlag (
        variable v : inout TwoProcess_r;
        TecInc     : in natural;
        RecInc     : in natural;
        ListenOnly : in std_logic) is
        variable Active_v : boolean;
    begin
        Active_v      := not isPassive(v) and ListenOnly = '0';
        incCounters(v, TecInc, RecInc, ListenOnly);
        v.Fsm         := ErrFlag_s;
        v.BitCnt      := (others => '0');
        v.FlagIsError := '1';
        v.EqCnt       := (others => '0');
        v.StuffNext   := '0';
        v.InArb       := '0';
        if Active_v then
            v.FlagActive := '1';
            v.TxBit      := Dominant_c;
            v.Monitor    := '1';
        else
            v.FlagActive := '0';
            v.TxBit      := Recessive_c;
            v.Monitor    := '0';
        end if;
        -- A failed attempt of an aborted frame drops the frame
        if v.IsTx = '1' and v.TxAbortReq = '1' then
            v.TxPending  := '0';
            v.TxAbortReq := '0';
            v.TxAborted  := '1';
        end if;
        -- Bus off (the node is error passive before, so the flag would be recessive anyway)
        if v.Tec >= 256 then
            v.Fsm        := BusOff_s;
            v.BusOff     := '1';
            v.IsTx       := '0';
            v.TxBit      := Recessive_c;
            v.Monitor    := '0';
            v.RecessCnt  := (others => '0');
            v.SeqCnt     := (others => '0');
            v.RecoverReq := '0';
        end if;
    end procedure;

    -- Start of an overload flag at the next bit
    procedure startOverloadFlag (
        variable v : inout TwoProcess_r;
        ListenOnly : in std_logic) is
    begin
        v.Fsm         := OvlFlag_s;
        v.BitCnt      := (others => '0');
        v.FlagIsError := '0';
        v.FlagActive  := not ListenOnly;
        v.TxBit       := ListenOnly; -- dominant unless listen-only
        v.Monitor     := not ListenOnly;
    end procedure;

    -- Start of frame (SOF sampled): the next bit is the first identifier bit
    procedure startFrame (
        variable v : inout TwoProcess_r) is
    begin
        v.Fsm       := Id_s;
        v.BitCnt    := (others => '0');
        v.Crc       := (others => '0'); -- SOF is a 0, the CRC stays 0
        v.CrcErr    := '0';
        v.StuffCnt  := to_unsigned(1, v.StuffCnt'length);
        v.StuffLast := Dominant_c;
        v.StuffNext := '0';
        v.RxIdExt   := (others => '0');
        v.RxData    := (others => '0');
    end procedure;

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
        report "osh_intf_can_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v        : TwoProcess_r;
            variable RxBus_v     : std_logic;
            variable Edge_v      : boolean;
            variable HardSync_v  : boolean;
            variable Sample_v    : boolean;
            variable BitStart_v  : boolean;
            variable Prescaler_v : unsigned(9 downto 0);
            variable Tseg1_v     : unsigned(5 downto 0);
            variable Tseg2_v     : unsigned(5 downto 0);
            variable Sjw_v       : unsigned(5 downto 0);
            variable SampleTq_v  : unsigned(5 downto 0);
            variable LastTq_v    : unsigned(5 downto 0);
            variable PhaseErr_v  : unsigned(5 downto 0);
            variable Bit_v       : std_logic;
            variable Handled_v   : boolean;
            variable CrcNxt_v    : std_logic;
            variable MayTx_v     : boolean;
        begin
            -- *** Hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Default values of the events ***
            v.RxValid   := '0';
            v.TxDone    := '0';
            v.TxAborted := '0';
            v.TxArbLost := '0';
            v.ErrBit    := '0';
            v.ErrStuff  := '0';
            v.ErrCrc    := '0';
            v.ErrForm   := '0';
            v.ErrAck    := '0';

            -- *** Transmit frame interface ***
            if Tx_Valid(copy) = '1' and c.TxPending = '0' then
                v.TxPending  := '1';
                v.TxAbortReq := '0';
                v.TxId       := Tx_Id(copy);
                v.TxIde      := Tx_Ide(copy);
                v.TxRtr      := Tx_Rtr(copy);
                v.TxDlc      := Tx_Dlc(copy);
                v.TxData     := Tx_Data(copy);
            end if;
            if Tx_Abort(copy) = '1' and c.TxPending = '1' then
                if c.IsTx = '1' then
                    -- Frame on the bus: dropped after a failed attempt, kept on success
                    v.TxAbortReq := '1';
                else
                    v.TxPending  := '0';
                    v.TxAbortReq := '0';
                    v.TxAborted  := '1';
                end if;
            end if;

            -- *** Bus-off recovery request ***
            if Ctrl_Recover(copy) = '1' and c.BusOff = '1' then
                v.RecoverReq := '1';
            end if;

            -- *** Bit timing ***
            -- Bus value: the own transmit bit in loopback mode
            if Cfg_Loopback(copy) = '1' then
                RxBus_v := c.CanTxInt;
            else
                RxBus_v := RxSync(copy);
            end if;
            Edge_v   := c.RxPrev = Recessive_c and RxBus_v = Dominant_c; -- only recessive to dominant edges
            v.RxPrev := RxBus_v;

            Prescaler_v := unsigned(Cfg_Prescaler(copy));
            if Prescaler_v = 0 then
                Prescaler_v := to_unsigned(1, Prescaler_v'length);
            end if;
            Tseg1_v := resize(unsigned(Cfg_Tseg1(copy)), Tseg1_v'length);
            Tseg2_v := resize(unsigned(Cfg_Tseg2(copy)), Tseg2_v'length);
            Sjw_v   := resize(unsigned(Cfg_Sjw(copy)), Sjw_v'length);

            Sample_v   := false;
            BitStart_v := false;
            HardSync_v := c.Fsm = Idle_s or c.Fsm = Integrating_s or c.Fsm = Suspend_s or c.Fsm = BusOff_s;

            -- Synchronisation (Bosch 2.0 part B section 10): one per bit, only after a recessive sample
            if Edge_v and c.SyncDone = '0' and c.LastSample = Recessive_c and Cfg_Enable(copy) = '1' then
                SampleTq_v := Tseg1_v + v.Lengthen;
                LastTq_v   := SampleTq_v + Tseg2_v - v.Shorten;
                if HardSync_v then
                    -- Hard synchronisation: the bit time restarts with SYNC_SEG at the edge
                    v.PrescCnt := (others => '0');
                    v.TqCnt    := (others => '0');
                    v.Lengthen := (others => '0');
                    v.Shorten  := (others => '0');
                    v.SyncDone := '1';
                    BitStart_v := true;
                elsif c.TqCnt = 0 then
                    -- Edge within SYNC_SEG: phase error 0
                    null;
                elsif c.TqCnt <= SampleTq_v then
                    -- Positive phase error (edge before the sample point): lengthen PHASE_SEG1; not while
                    -- the node transmits a dominant bit (rule 4)
                    if c.CanTxInt = Recessive_c then
                        PhaseErr_v := c.TqCnt;
                        if PhaseErr_v <= Sjw_v then
                            -- Same as a hard synchronisation (the same bit restarts)
                            v.PrescCnt := (others => '0');
                            v.TqCnt    := (others => '0');
                            v.Lengthen := (others => '0');
                        else
                            v.Lengthen := resize(Sjw_v, v.Lengthen'length);
                        end if;
                        v.SyncDone := '1';
                    end if;
                else
                    -- Negative phase error (edge after the sample point): shorten PHASE_SEG2
                    PhaseErr_v := LastTq_v - c.TqCnt + 1;
                    if PhaseErr_v <= Sjw_v then
                        -- Same as a hard synchronisation (the next bit starts at the edge)
                        v.PrescCnt := (others => '0');
                        v.TqCnt    := (others => '0');
                        v.Lengthen := (others => '0');
                        v.Shorten  := (others => '0');
                        BitStart_v := true;
                    else
                        v.Shorten := resize(Sjw_v, v.Shorten'length);
                    end if;
                    v.SyncDone := '1';
                end if;
            end if;

            -- Time quanta and segments
            SampleTq_v := Tseg1_v + v.Lengthen;
            LastTq_v   := SampleTq_v + Tseg2_v - v.Shorten;
            if v.PrescCnt >= Prescaler_v - 1 then
                v.PrescCnt := (others => '0');
                if v.TqCnt = SampleTq_v then
                    Sample_v := true;
                end if;
                if v.TqCnt >= LastTq_v then
                    v.TqCnt    := (others => '0');
                    v.Lengthen := (others => '0');
                    v.Shorten  := (others => '0');
                    BitStart_v := true;
                else
                    v.TqCnt := v.TqCnt + 1;
                end if;
            else
                v.PrescCnt := v.PrescCnt + 1;
            end if;

            if Cfg_Enable(copy) = '0' then
                Sample_v   := false;
                BitStart_v := false;
            end if;
            if Sample_v then
                v.SyncDone   := '0';
                v.LastSample := RxBus_v;
            end if;

            -- *** Bit stream processing at the sample point ***
            if Sample_v then
                Bit_v     := RxBus_v;
                Handled_v := false;
                MayTx_v   := c.TxPending = '1' and c.TxAbortReq = '0' and Cfg_ListenOnly(copy) = '0';

                -- Bit monitoring of the frame bits the node sends (Bosch 2.0 part B section 7.1)
                if c.Monitor = '1' and Bit_v /= c.TxBit and (isFrameField(c.Fsm) or c.Fsm = Idle_s) then
                    Handled_v := true;
                    if c.StuffNext = '1' and c.InArb = '1' and c.TxBit = Recessive_c then
                        -- Stuff error on a recessive stuff bit in the arbitration field: no TEC change
                        -- (exception 2 of section 8 rule 3)
                        v.ErrStuff := '1';
                        startErrorFlag(v, 0, 0, Cfg_ListenOnly(copy));
                    elsif c.StuffNext = '0' and c.InArb = '1' and c.TxBit = Recessive_c then
                        -- Arbitration lost: continue as receiver, the frame stays pending
                        Handled_v   := false;
                        v.IsTx      := '0';
                        v.Monitor   := '0';
                        v.TxArbLost := '1';
                        if c.TxAbortReq = '1' then
                            v.TxPending  := '0';
                            v.TxAbortReq := '0';
                            v.TxAborted  := '1';
                        end if;
                    elsif c.Fsm = AckSlot_s and c.IsTx = '1' and c.TxBit = Recessive_c then
                        -- Dominant acknowledge on the recessive ACK slot of the transmitter
                        Handled_v := false;
                    elsif c.IsTx = '1' then
                        v.ErrBit := '1';
                        startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                    else
                        -- Receiver sending the acknowledge
                        v.ErrBit := '1';
                        startErrorFlag(v, 0, 1, Cfg_ListenOnly(copy));
                    end if;
                end if;

                -- Stuff bits (from SOF to the end of the CRC sequence)
                if not Handled_v and c.StuffNext = '1' and isFrameField(c.Fsm) then
                    Handled_v := true;
                    if Bit_v = c.StuffLast then
                        v.ErrStuff := '1';
                        if v.IsTx = '1' then
                            startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                        else
                            startErrorFlag(v, 0, 1, Cfg_ListenOnly(copy));
                        end if;
                    else
                        v.StuffNext := '0';
                        v.StuffCnt  := to_unsigned(1, v.StuffCnt'length);
                        v.StuffLast := Bit_v;
                    end if;
                end if;

                if not Handled_v then

                    -- Stuff counting of the data bits of the stuffed fields
                    case c.Fsm is
                        when Id_s | SrrRtr_s | Ide_s | IdExt_s | RtrExt_s | R1_s | R0_s | Dlc_s | Data_s | Crc_s =>
                            if Bit_v = c.StuffLast then
                                v.StuffCnt := c.StuffCnt + 1;
                            else
                                v.StuffCnt  := to_unsigned(1, v.StuffCnt'length);
                                v.StuffLast := Bit_v;
                            end if;
                            if v.StuffCnt = 5 then
                                v.StuffNext := '1';
                            end if;
                            -- CRC over SOF, arbitration, control and data field
                            if c.Fsm /= Crc_s then
                                CrcNxt_v := Bit_v xor c.Crc(14);
                                v.Crc    := c.Crc(13 downto 0) & '0';
                                if CrcNxt_v = '1' then
                                    v.Crc := v.Crc xor CrcPolynomial_c;
                                end if;
                            end if;
                        when others => null;
                    end case;

                    case c.Fsm is

                        -- *** Bus integration and idle ***
                        when Integrating_s =>
                            if Bit_v = Recessive_c then
                                if c.RecessCnt = 10 then
                                    v.RecessCnt := (others => '0');
                                    v.Fsm       := Idle_s;
                                else
                                    v.RecessCnt := c.RecessCnt + 1;
                                end if;
                            else
                                v.RecessCnt := (others => '0');
                            end if;

                        when Idle_s =>
                            if Bit_v = Dominant_c then
                                -- Start of frame (own or of another node)
                                startFrame(v);
                            end if;

                        -- *** Arbitration and control field ***
                        when Id_s =>
                            v.RxIdBase(10 - to_integer(c.BitCnt)) := Bit_v;
                            if c.BitCnt = 10 then
                                v.Fsm    := SrrRtr_s;
                                v.BitCnt := (others => '0');
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        when SrrRtr_s =>
                            v.RxSrrRtr := Bit_v;
                            v.Fsm      := Ide_s;

                        when Ide_s =>
                            v.RxIde := Bit_v;
                            if Bit_v = Dominant_c then
                                -- Standard format: the previous bit was RTR
                                v.RxRtr := c.RxSrrRtr;
                                v.Fsm   := R0_s;
                            else
                                v.Fsm := IdExt_s;
                            end if;

                        when IdExt_s =>
                            v.RxIdExt(17 - to_integer(c.BitCnt)) := Bit_v;
                            if c.BitCnt = 17 then
                                v.Fsm    := RtrExt_s;
                                v.BitCnt := (others => '0');
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        when RtrExt_s =>
                            v.RxRtr := Bit_v;
                            v.Fsm   := R1_s;

                        when R1_s =>
                            v.Fsm := R0_s;

                        when R0_s =>
                            v.Fsm    := Dlc_s;
                            v.BitCnt := (others => '0');

                        when Dlc_s =>
                            v.RxDlc(3 - to_integer(c.BitCnt)) := Bit_v;
                            if c.BitCnt = 3 then
                                v.BitCnt := (others => '0');
                                -- Data field: 0 to 8 bytes (DLC 9 to 15 mean 8 bytes), none in a remote frame
                                if c.RxRtr = Recessive_c or (c.RxDlc(3 downto 1) = "000" and Bit_v = '0') then
                                    v.DataBits := (others => '0');
                                    v.Fsm      := Crc_s;
                                else
                                    if c.RxDlc(3) = '1' then
                                        v.DataBits := to_unsigned(64, v.DataBits'length);
                                    else
                                        v.DataBits := resize(unsigned(c.RxDlc(2 downto 1) & Bit_v) & "000", v.DataBits'length);
                                    end if;
                                    v.Fsm := Data_s;
                                end if;
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        when Data_s =>
                            v.RxData(63 - to_integer(c.BitCnt)) := Bit_v;
                            if c.BitCnt = c.DataBits - 1 then
                                v.Fsm    := Crc_s;
                                v.BitCnt := (others => '0');
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        -- *** CRC, acknowledge and end of frame ***
                        when Crc_s =>
                            if Bit_v /= c.Crc(14 - to_integer(c.BitCnt)) then
                                v.CrcErr := '1';
                            end if;
                            if c.BitCnt = 14 then
                                v.Fsm := CrcDel_s;
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        when CrcDel_s =>
                            if Bit_v = Dominant_c then
                                v.ErrForm := '1';
                                if c.IsTx = '1' then
                                    startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                                else
                                    startErrorFlag(v, 0, 1, Cfg_ListenOnly(copy));
                                end if;
                            else
                                v.Fsm := AckSlot_s;
                            end if;

                        when AckSlot_s =>
                            if c.IsTx = '1' then
                                if Bit_v = Recessive_c then
                                    -- Acknowledgment error; exception 1 of rule 3 for an error passive
                                    -- transmitter is resolved during its passive error flag
                                    v.ErrAck := '1';
                                    if isPassive(c) then
                                        startErrorFlag(v, 0, 0, Cfg_ListenOnly(copy));
                                        v.AckErrPass := '1';
                                    else
                                        startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                                    end if;
                                else
                                    v.Fsm := AckDel_s;
                                end if;
                            else
                                -- Successful reception (rule 8): ACK sent and seen
                                if c.Monitor = '1' and Cfg_ListenOnly(copy) = '0' then
                                    if c.Rec > 127 then
                                        v.Rec := to_unsigned(119, v.Rec'length);
                                    elsif c.Rec > 0 then
                                        v.Rec := c.Rec - 1;
                                    end if;
                                end if;
                                v.Fsm := AckDel_s;
                            end if;

                        when AckDel_s =>
                            if Bit_v = Dominant_c then
                                v.ErrForm := '1';
                                if c.IsTx = '1' then
                                    startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                                else
                                    startErrorFlag(v, 0, 1, Cfg_ListenOnly(copy));
                                end if;
                            elsif c.CrcErr = '1' and c.IsTx = '0' then
                                -- CRC error: error flag after the ACK delimiter (section 7.2)
                                v.ErrCrc := '1';
                                startErrorFlag(v, 0, 1, Cfg_ListenOnly(copy));
                            else
                                v.Fsm    := Eof_s;
                                v.BitCnt := (others => '0');
                            end if;

                        when Eof_s =>
                            if Bit_v = Dominant_c and not (c.BitCnt = 6 and c.IsTx = '0') then
                                -- Form error (a receiver ignores the last bit, section 5)
                                v.ErrForm := '1';
                                if c.IsTx = '1' then
                                    startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                                else
                                    startErrorFlag(v, 0, 1, Cfg_ListenOnly(copy));
                                end if;
                            else
                                -- Receiver: valid after the last but one bit of EOF
                                if c.BitCnt = 5 and (c.IsTx = '0' or Cfg_Loopback(copy) = '1') then
                                    v.RxValid := '1';
                                end if;
                                if c.BitCnt = 6 then
                                    -- Transmitter: valid after the last bit of EOF (rule 7)
                                    if c.IsTx = '1' then
                                        v.TxDone     := '1';
                                        v.TxPending  := '0';
                                        v.TxAbortReq := '0';
                                        if c.Tec > 0 and Cfg_ListenOnly(copy) = '0' then
                                            v.Tec := c.Tec - 1;
                                        end if;
                                    end if;
                                    v.Fsm    := Intermission_s;
                                    v.BitCnt := (others => '0');
                                else
                                    v.BitCnt := c.BitCnt + 1;
                                end if;
                            end if;

                        -- *** Interframe space ***
                        when Intermission_s =>
                            if Bit_v = Dominant_c then
                                if c.BitCnt = 2 then
                                    -- Dominant third bit: start of frame; a pending frame continues with its
                                    -- identifier without SOF (section 3.2.5)
                                    startFrame(v);
                                    v.IsTx := '1' when MayTx_v and not (c.IsTx = '1' and isPassive(c)) else '0';
                                else
                                    -- Overload condition 2
                                    startOverloadFlag(v, Cfg_ListenOnly(copy));
                                end if;
                            elsif c.BitCnt = 2 then
                                v.BitCnt := (others => '0');
                                if c.IsTx = '1' and isPassive(c) then
                                    v.Fsm := Suspend_s;
                                else
                                    v.Fsm := Idle_s;
                                end if;
                                v.IsTx := '0';
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        when Suspend_s =>
                            if Bit_v = Dominant_c then
                                -- Another node starts a frame: become its receiver
                                startFrame(v);
                            elsif c.BitCnt = 7 then
                                v.Fsm    := Idle_s;
                                v.BitCnt := (others => '0');
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        -- *** Error and overload frames ***
                        when ErrFlag_s =>
                            if c.FlagActive = '1' then
                                if Bit_v = Recessive_c then
                                    -- Bit error during an active error flag (rules 4 and 5)
                                    v.ErrBit := '1';
                                    if c.IsTx = '1' then
                                        startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                                    else
                                        startErrorFlag(v, 0, 8, Cfg_ListenOnly(copy));
                                    end if;
                                elsif c.BitCnt = 5 then
                                    v.Fsm        := DelimWait_s;
                                    v.DomCnt     := (others => '0');
                                    v.FirstAfter := '1';
                                else
                                    v.BitCnt := c.BitCnt + 1;
                                end if;
                            else
                                -- Passive error flag: complete after 6 consecutive equal bits
                                if c.EqCnt /= 0 and Bit_v = c.EqVal then
                                    v.EqCnt := c.EqCnt + 1;
                                else
                                    v.EqCnt := to_unsigned(1, v.EqCnt'length);
                                    v.EqVal := Bit_v;
                                end if;
                                if Bit_v = Dominant_c and c.AckErrPass = '1' then
                                    -- Exception 1 of rule 3 does not apply: dominant bit during the flag
                                    incCounters(v, 8, 0, Cfg_ListenOnly(copy));
                                    v.AckErrPass := '0';
                                    if v.Tec >= 256 then
                                        v.Fsm        := BusOff_s;
                                        v.BusOff     := '1';
                                        v.IsTx       := '0';
                                        v.RecessCnt  := (others => '0');
                                        v.SeqCnt     := (others => '0');
                                        v.RecoverReq := '0';
                                    end if;
                                end if;
                                if v.Fsm = ErrFlag_s and v.EqCnt = 6 then
                                    v.Fsm        := DelimWait_s;
                                    v.DomCnt     := (others => '0');
                                    v.FirstAfter := '1';
                                    v.AckErrPass := '0';
                                end if;
                            end if;

                        when OvlFlag_s =>
                            if Bit_v = Recessive_c and c.FlagActive = '1' then
                                -- Bit error during an overload flag (rules 4 and 5)
                                v.ErrBit := '1';
                                if c.IsTx = '1' then
                                    startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                                else
                                    startErrorFlag(v, 0, 8, Cfg_ListenOnly(copy));
                                end if;
                            elsif c.BitCnt = 5 then
                                v.Fsm        := DelimWait_s;
                                v.DomCnt     := (others => '0');
                                v.FirstAfter := '1';
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        when DelimWait_s =>
                            -- Wait for the first recessive bit of the delimiter
                            v.FirstAfter := '0';
                            if Bit_v = Dominant_c then
                                -- Rule 2: dominant first bit after an error flag at a receiver
                                if c.FirstAfter = '1' and c.FlagIsError = '1' and c.IsTx = '0' then
                                    incCounters(v, 0, 8, Cfg_ListenOnly(copy));
                                end if;
                                -- Rule 6: every 8 further consecutive dominant bits
                                if c.DomCnt = 7 then
                                    v.DomCnt := (others => '0');
                                    if c.IsTx = '1' then
                                        incCounters(v, 8, 0, Cfg_ListenOnly(copy));
                                    else
                                        incCounters(v, 0, 8, Cfg_ListenOnly(copy));
                                    end if;
                                else
                                    v.DomCnt := c.DomCnt + 1;
                                end if;
                                if v.Tec >= 256 then
                                    v.Fsm        := BusOff_s;
                                    v.BusOff     := '1';
                                    v.IsTx       := '0';
                                    v.RecessCnt  := (others => '0');
                                    v.SeqCnt     := (others => '0');
                                    v.RecoverReq := '0';
                                end if;
                            else
                                v.Fsm    := Delim_s;
                                v.BitCnt := to_unsigned(1, v.BitCnt'length);
                            end if;

                        when Delim_s =>
                            if Bit_v = Dominant_c then
                                if c.BitCnt = 7 then
                                    -- Overload condition 3 (no counter change)
                                    startOverloadFlag(v, Cfg_ListenOnly(copy));
                                else
                                    v.ErrForm := '1';
                                    if c.IsTx = '1' then
                                        startErrorFlag(v, 8, 0, Cfg_ListenOnly(copy));
                                    else
                                        startErrorFlag(v, 0, 1, Cfg_ListenOnly(copy));
                                    end if;
                                end if;
                            elsif c.BitCnt = 7 then
                                v.Fsm    := Intermission_s;
                                v.BitCnt := (others => '0');
                            else
                                v.BitCnt := c.BitCnt + 1;
                            end if;

                        -- *** Bus off: recovery after 128 x 11 recessive bits (rule 12) ***
                        when BusOff_s =>
                            if AutoRecover_g or c.RecoverReq = '1' then
                                if Bit_v = Recessive_c then
                                    if c.RecessCnt = 10 then
                                        v.RecessCnt := (others => '0');
                                        if c.SeqCnt = 127 then
                                            v.SeqCnt     := (others => '0');
                                            v.Tec        := (others => '0');
                                            v.Rec        := (others => '0');
                                            v.BusOff     := '0';
                                            v.RecoverReq := '0';
                                            v.Fsm        := Idle_s;
                                        else
                                            v.SeqCnt := c.SeqCnt + 1;
                                        end if;
                                    else
                                        v.RecessCnt := c.RecessCnt + 1;
                                    end if;
                                else
                                    v.RecessCnt := (others => '0');
                                end if;
                            end if;

                        -- coverage off
                        when others => -- unreachable
                            v.Fsm := Integrating_s;
                        -- coverage on

                    end case;

                end if;

                -- *** Bit to send next ***
                if isFrameField(v.Fsm) then
                    if v.IsTx = '1' then
                        v.Monitor := '1';
                        if v.StuffNext = '1' then
                            v.TxBit := not v.StuffLast;
                        else

                            case v.Fsm is
                                when Id_s =>
                                    v.TxBit := v.TxId(28 - to_integer(v.BitCnt));
                                when SrrRtr_s =>
                                    v.TxBit := v.TxIde or v.TxRtr; -- SRR (recessive) or RTR
                                when Ide_s =>
                                    v.TxBit := v.TxIde;
                                when IdExt_s =>
                                    v.TxBit := v.TxId(17 - to_integer(v.BitCnt));
                                when RtrExt_s =>
                                    v.TxBit := v.TxRtr;
                                when R1_s | R0_s =>
                                    v.TxBit := Dominant_c;
                                when Dlc_s =>
                                    v.TxBit := v.TxDlc(3 - to_integer(v.BitCnt));
                                when Data_s =>
                                    v.TxBit := v.TxData(63 - to_integer(v.BitCnt));
                                when Crc_s =>
                                    v.TxBit := v.Crc(14 - to_integer(v.BitCnt));
                                when AckSlot_s =>
                                    v.TxBit := not Cfg_Loopback(copy); -- own acknowledge in loopback mode
                                when others =>
                                    v.TxBit := Recessive_c; -- delimiters, EOF
                            end case;

                        end if;
                        -- Arbitration field of the next bit
                        if v.Fsm = Id_s or v.Fsm = SrrRtr_s or v.Fsm = IdExt_s or v.Fsm = RtrExt_s or
                           (v.Fsm = Ide_s and v.TxIde = '1') then
                            v.InArb := '1';
                        else
                            v.InArb := '0';
                        end if;
                    else
                        -- Receiver: recessive, except the acknowledge of a frame with a matching CRC
                        v.InArb := '0';
                        if v.Fsm = AckSlot_s and v.CrcErr = '0' and Cfg_ListenOnly(copy) = '0' then
                            v.TxBit   := Dominant_c;
                            v.Monitor := '1';
                        else
                            v.TxBit   := Recessive_c;
                            v.Monitor := '0';
                        end if;
                    end if;
                elsif v.Fsm = Idle_s then
                    -- Start of frame of a pending frame (the bus is idle at this sample)
                    v.InArb := '0';
                    if MayTx_v and v.TxPending = '1' and v.TxAbortReq = '0' then
                        v.IsTx    := '1';
                        v.TxBit   := Dominant_c;
                        v.Monitor := '1';
                    else
                        v.IsTx    := '0';
                        v.TxBit   := Recessive_c;
                        v.Monitor := '0';
                    end if;
                elsif v.Fsm /= ErrFlag_s and v.Fsm /= OvlFlag_s then
                    -- Delimiters, interframe space, integration, bus off: recessive
                    v.InArb   := '0';
                    v.TxBit   := Recessive_c;
                    v.Monitor := '0';
                end if;
            end if;

            -- *** Transmit point: start of SYNC_SEG ***
            if BitStart_v then
                v.CanTxInt := v.TxBit;
            end if;

            -- *** Disabled controller: integrate again when enabled (fault confinement state is kept) ***
            if Cfg_Enable(copy) = '0' then
                v.PrescCnt   := (others => '0');
                v.TqCnt      := (others => '0');
                v.Lengthen   := (others => '0');
                v.Shorten    := (others => '0');
                v.SyncDone   := '0';
                v.LastSample := Recessive_c;
                v.CanTxInt   := Recessive_c;
                v.TxBit      := Recessive_c;
                v.Monitor    := '0';
                v.InArb      := '0';
                v.StuffNext  := '0';
                v.IsTx       := '0';
                v.RecessCnt  := (others => '0');
                if c.BusOff = '0' then
                    v.Fsm := Integrating_s;
                end if;
            end if;

            -- *** Aborted frame that is not on the bus (any more): dropped ***
            if v.TxAbortReq = '1' and v.IsTx = '0' then
                v.TxPending  := '0';
                v.TxAbortReq := '0';
                v.TxAborted  := '1';
            end if;

            -- *** Bus pin (recessive when not allowed to drive) ***
            if Cfg_Loopback(copy) = '1' or Cfg_ListenOnly(copy) = '1' or v.BusOff = '1' or Cfg_Enable(copy) = '0' then
                v.CanTx := Recessive_c;
            else
                v.CanTx := v.CanTxInt;
            end if;

            -- *** Outputs ***
            Tx_Ready(copy)   <= not c.TxPending;
            Tx_Done(copy)    <= c.TxDone;
            Tx_Aborted(copy) <= c.TxAborted;
            Tx_ArbLost(copy) <= c.TxArbLost;
            Rx_Valid(copy)   <= c.RxValid;
            Rx_Id(copy)      <= c.RxIdBase & c.RxIdExt;
            Rx_Ide(copy)     <= c.RxIde;
            Rx_Rtr(copy)     <= c.RxRtr;
            Rx_Dlc(copy)     <= c.RxDlc;
            Rx_Data(copy)    <= c.RxData;
            Stat_Tec(copy)   <= std_logic_vector(c.Tec);
            Stat_Rec(copy)   <= std_logic_vector(c.Rec);
            if c.BusOff = '1' then
                Stat_State(copy) <= "11";
            elsif isPassive(c) then
                Stat_State(copy) <= "01";
            else
                Stat_State(copy) <= "00";
            end if;
            Stat_BusIdle(copy) <= '1' when c.Fsm = Idle_s else '0';
            Err_Bit(copy)      <= c.ErrBit;
            Err_Stuff(copy)    <= c.ErrStuff;
            Err_Crc(copy)      <= c.ErrCrc;
            Err_Form(copy)     <= c.ErrForm;
            Err_Ack(copy)      <= c.ErrAck;
            Can_Tx(copy)       <= c.CanTx;

            -- *** Assign to signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Component Instantiations
        -------------------------------------------------------------------------------------------
        -- Synchroniser of the bus input (reset level recessive)
        SyncIn(copy)(0) <= Can_Rx(copy);
        RxSync(copy)    <= SyncOut(copy)(0);

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Process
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
                    r(i).PrescCnt   <= (others => '0');
                    r(i).TqCnt      <= (others => '0');
                    r(i).Lengthen   <= (others => '0');
                    r(i).Shorten    <= (others => '0');
                    r(i).SyncDone   <= '0';
                    r(i).RxPrev     <= Recessive_c;
                    r(i).LastSample <= Recessive_c;
                    r(i).CanTxInt   <= Recessive_c;
                    r(i).CanTx      <= Recessive_c;
                    r(i).Fsm        <= Integrating_s;
                    r(i).BitCnt     <= (others => '0');
                    r(i).TxBit      <= Recessive_c;
                    r(i).Monitor    <= '0';
                    r(i).InArb      <= '0';
                    r(i).StuffNext  <= '0';
                    r(i).IsTx       <= '0';
                    r(i).TxPending  <= '0';
                    r(i).TxAbortReq <= '0';
                    r(i).AckErrPass <= '0';
                    r(i).Tec        <= (others => '0');
                    r(i).Rec        <= (others => '0');
                    r(i).BusOff     <= '0';
                    r(i).RecessCnt  <= (others => '0');
                    r(i).SeqCnt     <= (others => '0');
                    r(i).RecoverReq <= '0';
                    r(i).RxValid    <= '0';
                    r(i).TxDone     <= '0';
                    r(i).TxAborted  <= '0';
                    r(i).TxArbLost  <= '0';
                    r(i).ErrBit     <= '0';
                    r(i).ErrStuff   <= '0';
                    r(i).ErrCrc     <= '0';
                    r(i).ErrForm    <= '0';
                    r(i).ErrAck     <= '0';
                end if;
            end if;
        end process;

    end generate;

    i_sync : entity work.osh_intf_sync_core
        generic map (
            Width_g      => 1,
            RstLevel_g   => Recessive_c,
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
