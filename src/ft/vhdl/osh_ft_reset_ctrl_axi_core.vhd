---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Commanded reset with an AXI4-Lite register interface: a full-word write of a 32-bit key drives
-- a registered reset pulse of a fixed number of clock cycles on RstOut (32-bit data width).
--
-- Documentation: doc/ft/osh_ft_reset_ctrl_axi.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_reset_ctrl_axi of Open Logic.
-- Wrappers:
--   osh_ft_reset_ctrl_axi            plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_reset_ctrl_axi_dtmr       ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_reset_ctrl_axi_core is
    generic (
        RstPulseCycles_g  : positive range 1 to 65535     := 16;
        Key_g             : std_logic_vector(31 downto 0) := x"50495045";
        AxiAddrWidth_g    : positive range 4 to 30        := 12;
        ReadTimeoutClks_g : positive                      := 100;
        Tmr_g             : tmr_mode_t                    := TmrNone_c
    );
    port (
        -- Control Ports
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
        S_AxiLite_WData   : in    tmr_slv_t(Tmr_g'range)(31 downto 0);
        S_AxiLite_WStrb   : in    tmr_slv_t(Tmr_g'range)(3 downto 0);
        S_AxiLite_WValid  : in    tmr_sl_t(Tmr_g'range);
        S_AxiLite_WReady  : out   tmr_sl_t(Tmr_g'range);
        -- B channel
        S_AxiLite_BResp   : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        S_AxiLite_BValid  : out   tmr_sl_t(Tmr_g'range);
        S_AxiLite_BReady  : in    tmr_sl_t(Tmr_g'range);
        -- R channel
        S_AxiLite_RData   : out   tmr_slv_t(Tmr_g'range)(31 downto 0);
        S_AxiLite_RResp   : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        S_AxiLite_RValid  : out   tmr_sl_t(Tmr_g'range);
        S_AxiLite_RReady  : in    tmr_sl_t(Tmr_g'range);
        -- Reset Output
        RstOut            : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_reset_ctrl_axi_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant EntityName_c : string := "osh_ft_reset_ctrl_axi";

    -- Register map (word addresses)
    constant IdWord_c     : natural := 0;
    constant CtrlWord_c   : natural := 1;
    constant StatusWord_c : natural := 2;

    -- ID register content: ASCII "RST" in [31:8], register map version 1 in [7:0]
    constant Id_c : std_logic_vector(31 downto 0) := x"52535401";

    constant PulseCntWidth_c : positive := log2ceil(RstPulseCycles_g + 1);
    constant CmdCntMax_c     : natural  := 2**16 - 1;

    type TwoProcess_r is record
        KeyPend   : std_logic;
        PulseCnt  : unsigned(PulseCntWidth_c - 1 downto 0);
        CmdCnt    : unsigned(15 downto 0);
        RstOut    : std_logic;
        RbRdData  : std_logic_vector(31 downto 0);
        RbRdValid : std_logic;
    end record;

    -- Power-up state: RstOut is '1' until the first clock edge after the release of Rst
    constant PowerUp_c : TwoProcess_r := (
        KeyPend   => '0',
        PulseCnt  => (others => '0'),
        CmdCnt    => (others => '0'),
        RstOut    => '1',
        RbRdData  => (others => '0'),
        RbRdValid => '0'
    );

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            KeyPend   => tmrVote(Regs(0).KeyPend, Regs(1).KeyPend, Regs(2).KeyPend),
            PulseCnt  => tmrVote(Regs(0).PulseCnt, Regs(1).PulseCnt, Regs(2).PulseCnt),
            CmdCnt    => tmrVote(Regs(0).CmdCnt, Regs(1).CmdCnt, Regs(2).CmdCnt),
            RstOut    => tmrVote(Regs(0).RstOut, Regs(1).RstOut, Regs(2).RstOut),
            RbRdData  => tmrVote(Regs(0).RbRdData, Regs(1).RbRdData, Regs(2).RbRdData),
            RbRdValid => tmrVote(Regs(0).RbRdValid, Regs(1).RbRdValid, Regs(2).RbRdValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1) := (others => PowerUp_c);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Register bus (from the AXI-Lite slave)
    signal Rb_Addr    : tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
    signal Rb_Wr      : tmr_sl_t(Tmr_g'range);
    signal Rb_ByteEna : tmr_slv_t(Tmr_g'range)(3 downto 0);
    signal Rb_WrData  : tmr_slv_t(Tmr_g'range)(31 downto 0);
    signal Rb_Rd      : tmr_sl_t(Tmr_g'range);

    -- Write response handshake
    signal Axi_BValid : tmr_sl_t(Tmr_g'range);

    -- Registers that drive an instance
    signal RbRdData  : tmr_slv_t(Tmr_g'range)(31 downto 0);
    signal RbRdValid : tmr_sl_t(Tmr_g'range);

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
        report "osh_ft_reset_ctrl_axi_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert (Key_g /= x"00000000") and (Key_g /= x"FFFFFFFF")
        report errorMessage(EntityName_c, "Key_g must not be all zeros or all ones " &
               "(the values of a stuck data bus).")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v       : TwoProcess_r;
            variable WordAddr_v : natural;
            variable KeyWr_v    : boolean;
        begin
            c := r_vote(copy);
            v := c;

            -- Pulse defaults
            v.RbRdValid := '0';

            WordAddr_v := fromUslv(Rb_Addr(copy)(AxiAddrWidth_g - 1 downto 2));

            -- Write decode: a command is a full-word write of the key to CTRL. Every write updates the
            -- pending flag, so a key seen earlier never acts on a later write. Writes to read-only or
            -- unmapped words are ignored (the AXI response is OKAY).
            KeyWr_v := (Rb_Wr(copy) = '1') and (WordAddr_v = CtrlWord_c) and
                       (Rb_WrData(copy) = Key_g) and (Rb_ByteEna(copy) = "1111");
            if Rb_Wr(copy) = '1' then
                v.KeyPend := choose(KeyWr_v, '1', '0');
            end if;

            -- The command acts at the write response handshake of the same transaction. The slave
            -- raises Rb_Wr and BValid in the same cycle, so the current write is evaluated directly
            -- and a write response held off by BReady through the pending flag.
            if (Axi_BValid(copy) = '1') and (S_AxiLite_BReady(copy) = '1') and (KeyWr_v or c.KeyPend = '1') then
                v.PulseCnt := to_unsigned(RstPulseCycles_g, PulseCntWidth_c);
                if c.CmdCnt /= CmdCntMax_c then
                    v.CmdCnt := c.CmdCnt + 1;
                end if;
                v.KeyPend := '0';
            elsif c.PulseCnt /= 0 then
                v.PulseCnt := c.PulseCnt - 1;
            end if;

            -- Registered reset output
            if v.PulseCnt /= 0 then
                v.RstOut := '1';
            else
                v.RstOut := '0';
            end if;

            -- Read decode. Unmapped addresses are intentionally not acknowledged: the AXI-Lite slave
            -- signals an error to the master via its read timeout.
            if Rb_Rd(copy) = '1' then
                if WordAddr_v = IdWord_c then
                    v.RbRdData  := Id_c;
                    v.RbRdValid := '1';
                elsif WordAddr_v = CtrlWord_c then
                    v.RbRdData  := (others => '0');
                    v.RbRdValid := '1';
                elsif WordAddr_v = StatusWord_c then
                    v.RbRdData               := (others => '0');
                    v.RbRdData(31 downto 16) := std_logic_vector(c.CmdCnt);
                    v.RbRdData(0)            := c.RstOut;
                    v.RbRdValid              := '1';
                end if;
            end if;

            r_next(copy) <= v;
        end process;

        -- Outputs
        RstOut(copy)           <= r_vote(copy).RstOut;
        S_AxiLite_BValid(copy) <= Axi_BValid(copy);

        RbRdData(copy)  <= r_vote(copy).RbRdData;
        RbRdValid(copy) <= r_vote(copy).RbRdValid;

    end generate;

    -- *** Sequential Process ***
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).KeyPend   <= '0';
                    r(i).PulseCnt  <= (others => '0');
                    r(i).CmdCnt    <= (others => '0');
                    r(i).RstOut    <= '1';
                    r(i).RbRdValid <= '0';
                end if;
            end if;
        end process;

    end generate;

    -- *** AXI-Lite Slave ***
    i_slave : entity work.osh_axi_lite_slave_core
        generic map (
            AxiAddrWidth_g    => AxiAddrWidth_g,
            AxiDataWidth_g    => 32,
            ReadTimeoutClks_g => ReadTimeoutClks_g,
            Tmr_g             => Tmr_g
        )
        port map (
            Clk               => Clk,
            Rst               => Rst,
            S_AxiLite_ArAddr  => S_AxiLite_ArAddr,
            S_AxiLite_ArValid => S_AxiLite_ArValid,
            S_AxiLite_ArReady => S_AxiLite_ArReady,
            S_AxiLite_AwAddr  => S_AxiLite_AwAddr,
            S_AxiLite_AwValid => S_AxiLite_AwValid,
            S_AxiLite_AwReady => S_AxiLite_AwReady,
            S_AxiLite_WData   => S_AxiLite_WData,
            S_AxiLite_WStrb   => S_AxiLite_WStrb,
            S_AxiLite_WValid  => S_AxiLite_WValid,
            S_AxiLite_WReady  => S_AxiLite_WReady,
            S_AxiLite_BResp   => S_AxiLite_BResp,
            S_AxiLite_BValid  => Axi_BValid,
            S_AxiLite_BReady  => S_AxiLite_BReady,
            S_AxiLite_RData   => S_AxiLite_RData,
            S_AxiLite_RResp   => S_AxiLite_RResp,
            S_AxiLite_RValid  => S_AxiLite_RValid,
            S_AxiLite_RReady  => S_AxiLite_RReady,
            Rb_Addr           => Rb_Addr,
            Rb_Wr             => Rb_Wr,
            Rb_ByteEna        => Rb_ByteEna,
            Rb_WrData         => Rb_WrData,
            Rb_Rd             => Rb_Rd,
            Rb_RdData         => RbRdData,
            Rb_RdValid        => RbRdValid
        );

end architecture;
