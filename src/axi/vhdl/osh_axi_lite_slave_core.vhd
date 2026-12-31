---------------------------------------------------------------------------------------------------
--  Copyright (c) 2024 by Oliver Bruendler
--  Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements an AXI-Lite Slave Interface, which can be used to
-- access registers and memory. On the user-side it provides a simple
-- read/write/address/data interface.
--
-- Documentation: doc/axi/osh_axi_lite_slave.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_axi_lite_slave of Open Logic.
-- Wrappers:
--   osh_axi_lite_slave               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_axi_lite_slave_dtmr          ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_axi_pkg_protocol.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_axi_lite_slave_core is
    generic (
        AxiAddrWidth_g    : positive   := 8;
        AxiDataWidth_g    : positive   := 32;
        ReadTimeoutClks_g : positive   := 100;
        AsyncReset_g      : boolean    := false;
        ResetAll_g        : boolean    := false;
        Tmr_g             : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Sgignals
        Clk               : in    std_logic;
        Rst               : in    tmr_sl_t(Tmr_g'range);
        -- AXI-Lite Interface
        -- AR channel
        S_AxiLite_ArAddr  : in    tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
        S_AxiLite_ArValid : in    tmr_sl_t(Tmr_g'range);
        S_AxiLite_ArReady : out   tmr_sl_t(Tmr_g'range);
        -- AW channel
        S_AxiLite_AwAddr  : in    tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
        S_AxiLite_AwValid : in    tmr_sl_t(Tmr_g'range);
        S_AxiLite_AwReady : out   tmr_sl_t(Tmr_g'range);
        -- W channel
        S_AxiLite_WData   : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
        S_AxiLite_WStrb   : in    tmr_slv_t(Tmr_g'range)((AxiDataWidth_g/8) - 1 downto 0);
        S_AxiLite_WValid  : in    tmr_sl_t(Tmr_g'range);
        S_AxiLite_WReady  : out   tmr_sl_t(Tmr_g'range);
        -- B channel
        S_AxiLite_BResp   : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        S_AxiLite_BValid  : out   tmr_sl_t(Tmr_g'range);
        S_AxiLite_BReady  : in    tmr_sl_t(Tmr_g'range);
        -- R channel
        S_AxiLite_RData   : out   tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
        S_AxiLite_RResp   : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        S_AxiLite_RValid  : out   tmr_sl_t(Tmr_g'range);
        S_AxiLite_RReady  : in    tmr_sl_t(Tmr_g'range);
        -- Register Interface
        Rb_Addr           : out   tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
        Rb_Wr             : out   tmr_sl_t(Tmr_g'range);
        Rb_ByteEna        : out   tmr_slv_t(Tmr_g'range)((AxiDataWidth_g/8) - 1 downto 0);
        Rb_WrData         : out   tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
        Rb_Rd             : out   tmr_sl_t(Tmr_g'range);
        Rb_RdData         : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
        Rb_RdValid        : in    tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_axi_lite_slave_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- FSM Type
    type Fsm_t is (Idle, WrCmd, WrData, WrResp, RdCmd, RdData, RdResp);

    -- TwoProcess Record
    type TwoProcess_r is record
        State   : Fsm_t;
        ArReady : std_logic;
        AwReady : std_logic;
        WReady  : std_logic;
        BValid  : std_logic;
        RValid  : std_logic;
        RData   : std_logic_vector(AxiDataWidth_g - 1 downto 0);
        Addr    : std_logic_vector(AxiAddrWidth_g - 1 downto 0);
        ByteEna : std_logic_vector((AxiDataWidth_g/8) - 1 downto 0);
        WrData  : std_logic_vector(AxiDataWidth_g - 1 downto 0);
        Wr      : std_logic;
        Rd      : std_logic;
        RResp   : Resp_t;
        ToCnt   : natural range 0 to ReadTimeoutClks_g-1;
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        State   => Idle,
        ArReady => '0',
        AwReady => '0',
        WReady  => '0',
        BValid  => '0',
        RValid  => '0',
        RData   => (others => '0'),
        Addr    => (others => '0'),
        ByteEna => (others => '0'),
        WrData  => (others => '0'),
        Wr      => '0',
        Rd      => '0',
        RResp   => AxiResp_Okay_c,
        ToCnt   => 0
    );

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
            State   => tmrVote(Regs(0).State, Regs(1).State, Regs(2).State),
            ArReady => tmrVote(Regs(0).ArReady, Regs(1).ArReady, Regs(2).ArReady),
            AwReady => tmrVote(Regs(0).AwReady, Regs(1).AwReady, Regs(2).AwReady),
            WReady  => tmrVote(Regs(0).WReady, Regs(1).WReady, Regs(2).WReady),
            BValid  => tmrVote(Regs(0).BValid, Regs(1).BValid, Regs(2).BValid),
            RValid  => tmrVote(Regs(0).RValid, Regs(1).RValid, Regs(2).RValid),
            RData   => tmrVote(Regs(0).RData, Regs(1).RData, Regs(2).RData),
            Addr    => tmrVote(Regs(0).Addr, Regs(1).Addr, Regs(2).Addr),
            ByteEna => tmrVote(Regs(0).ByteEna, Regs(1).ByteEna, Regs(2).ByteEna),
            WrData  => tmrVote(Regs(0).WrData, Regs(1).WrData, Regs(2).WrData),
            Wr      => tmrVote(Regs(0).Wr, Regs(1).Wr, Regs(2).Wr),
            Rd      => tmrVote(Regs(0).Rd, Regs(1).Rd, Regs(2).Rd),
            RResp   => tmrVote(Regs(0).RResp, Regs(1).RResp, Regs(2).RResp),
            ToCnt   => tmrVote(Regs(0).ToCnt, Regs(1).ToCnt, Regs(2).ToCnt)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    constant EntityName_c : string  := "osh_axi_lite_slave";
    constant UnusedBits_c : natural := log2(AxiDataWidth_g/8);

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
        report "osh_axi_lite_slave_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert AxiDataWidth_g mod 8 = 0
        report errorMessage(EntityName_c, "AxiDataWidth_g must be a multiple of 8")
        severity failure;

    assert isPower2(AxiDataWidth_g/8)
        report errorMessage(EntityName_c, "AxiDataWidth_g must be 2^X bytes")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            -- Keep variables stable
            c := r_vote(copy);
            v := c;

            -- Default values
            v.ArReady := '0';
            v.AwReady := '0';
            v.Wr      := '0';
            v.Rd      := '0';

            -- FSM
            case c.State is
                -- Idle
                when Idle =>
                    -- Idle
                    if S_AxiLite_ArValid(copy) = '1' then
                        v.State   := RdCmd;
                        v.ArReady := '1';
                    elsif S_AxiLite_AwValid(copy) = '1' then
                        v.State   := WrCmd;
                        v.AwReady := '1';
                    end if;

                -- Write
                when WrCmd =>
                    -- Latch write command
                    v.Addr := S_AxiLite_AwAddr(copy)(S_AxiLite_AwAddr(copy)'high downto UnusedBits_c) & zerosVector(UnusedBits_c);
                    -- Get ready for write data
                    v.WReady := '1';
                    v.State  := WrData;

                when WrData =>
                    -- Receive write data
                    if S_AxiLite_WValid(copy) = '1' then
                        v.State   := WrResp;
                        v.WReady  := '0';
                        v.ByteEna := S_AxiLite_WStrb(copy);
                        v.WrData  := S_AxiLite_WData(copy);
                        v.Wr      := '1';
                        v.BValid  := '1';
                    end if;

                when WrResp =>
                    -- Wait for response transferred
                    if S_AxiLite_BReady(copy) = '1' then
                        v.State  := Idle;
                        v.BValid := '0';
                    end if;

                -- Read
                when RdCmd =>
                    -- Forward read command
                    v.Addr  := S_AxiLite_ArAddr(copy);
                    v.Rd    := '1';
                    v.State := RdData;
                    v.ToCnt := ReadTimeoutClks_g-1;

                when RdData =>
                    -- Wait for read data
                    if Rb_RdValid(copy) = '1' then
                        v.RData  := Rb_RdData(copy);
                        v.RValid := '1';
                        v.RResp  := AxiResp_Okay_c;
                        v.State  := RdResp;
                    end if;
                    -- Timeout handling
                    if v.ToCnt = 0 then
                        v.RValid := '1';
                        v.RResp  := AxiResp_SlvErr_c;
                        v.State  := RdResp;
                    else
                        v.ToCnt := v.ToCnt - 1;
                    end if;

                when RdResp =>
                    -- Wait for response transferred
                    if S_AxiLite_RReady(copy) = '1' then
                        v.State  := Idle;
                        v.RValid := '0';
                    end if;

                -- coverage off
                when others => v.State := Idle; -- unreachable code, safe recovery
                -- coverage on

            end case;

            -- Outputs AXI
            S_AxiLite_ArReady(copy) <= c.ArReady;
            S_AxiLite_AwReady(copy) <= c.AwReady;
            S_AxiLite_WReady(copy)  <= c.WReady;
            S_AxiLite_BResp(copy)   <= AxiResp_Okay_c; -- Writes can't fail
            S_AxiLite_BValid(copy)  <= c.BValid;
            S_AxiLite_RData(copy)   <= c.RData;
            S_AxiLite_RResp(copy)   <= c.RResp;
            S_AxiLite_RValid(copy)  <= c.RValid;

            -- Outputs RB
            Rb_Addr(copy)    <= c.Addr;
            Rb_ByteEna(copy) <= c.ByteEna;
            Rb_WrData(copy)  <= c.WrData;
            Rb_Wr(copy)      <= c.Wr;
            Rb_Rd(copy)      <= c.Rd;

            -- Assign signal
            r_next(copy) <= v;
        end process;

    end generate;

    -- *** Sequential Process ***
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk, Rst) is
        begin
            if AsyncReset_g and Rst(Src_c) = '1' then
                r(i) <= TwoProcessRst_c;
            elsif rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if not AsyncReset_g and Rst(Src_c) = '1' then
                    -- With TMR, every register is reset so that all copies start with the same value
                    if ResetAll_g or RegCopies_c > 1 then
                        r(i) <= TwoProcessRst_c;
                    else
                        r(i).State   <= Idle;
                        r(i).ArReady <= '0';
                        r(i).AwReady <= '0';
                        r(i).WReady  <= '0';
                        r(i).Wr      <= '0';
                        r(i).BValid  <= '0';
                        r(i).Rd      <= '0';
                        r(i).RValid  <= '0';
                    end if;
                end if;
            end if;
        end process;

    end generate;

end architecture;
