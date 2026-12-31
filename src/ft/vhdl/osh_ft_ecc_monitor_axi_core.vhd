---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- EDAC monitor with an AXI4-Lite register interface and interrupt output: osh_ft_ecc_monitor
-- behind an osh_axi_lite_slave, exposing the counters and event interrupts through a compact
-- register map (32-bit data width).
--
-- Documentation: doc/ft/osh_ft_ecc_monitor_axi.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ecc_monitor_axi of Open Logic.
-- Wrappers:
--   osh_ft_ecc_monitor_axi           plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ecc_monitor_axi_dtmr      ports with suffix _0/_1/_2, distributed TMR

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
entity osh_ft_ecc_monitor_axi_core is
    generic (
        Channels_g        : positive range 1 to 255;
        CounterWidth_g    : positive range 1 to 16 := 16;
        AxiAddrWidth_g    : positive range 6 to 30 := 12;
        ReadTimeoutClks_g : positive               := 100;
        Tmr_g             : tmr_mode_t             := TmrNone_c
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
        -- Event Inputs
        In_EccSec         : in    tmr_slv_t(Tmr_g'range)(Channels_g - 1 downto 0);
        In_EccDed         : in    tmr_slv_t(Tmr_g'range)(Channels_g - 1 downto 0);
        In_Valid          : in    tmr_slv_t(Tmr_g'range)(Channels_g - 1 downto 0) := (others => (others => '1'));
        -- Interrupt
        Irq               : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_ecc_monitor_axi_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant EntityName_c : string := "osh_ft_ecc_monitor_axi";

    -- Register map (word addresses)
    constant InfoWord_c      : natural  := 0;
    constant CtrlWord_c      : natural  := 1;
    constant IrqStatusWord_c : natural  := 2;
    constant IrqEnaWord_c    : natural  := 3;
    constant CntBaseByte_c   : positive := 16;
    constant CntBaseWord_c   : positive := CntBaseByte_c / 4;

    -- INFO register content: [7:0] Channels_g, [12:8] CounterWidth_g
    constant Info_c : std_logic_vector(31 downto 0) :=
        toUslv(0, 19) & toUslv(CounterWidth_g, 5) & toUslv(Channels_g, 8);

    constant ChannelBits_c : positive := max(log2ceil(Channels_g), 1);

    type TwoProcess_r is record
        IrqStatus    : std_logic_vector(1 downto 0);
        IrqEna       : std_logic_vector(1 downto 0);
        Irq          : std_logic;
        MonClr       : std_logic;
        MonRdEna     : std_logic;
        MonRdClr     : std_logic;
        MonRdChannel : std_logic_vector(ChannelBits_c - 1 downto 0);
        CntRdPend    : std_logic;
        RbRdData     : std_logic_vector(31 downto 0);
        RbRdValid    : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            IrqStatus    => tmrVote(Regs(0).IrqStatus, Regs(1).IrqStatus, Regs(2).IrqStatus),
            IrqEna       => tmrVote(Regs(0).IrqEna, Regs(1).IrqEna, Regs(2).IrqEna),
            Irq          => tmrVote(Regs(0).Irq, Regs(1).Irq, Regs(2).Irq),
            MonClr       => tmrVote(Regs(0).MonClr, Regs(1).MonClr, Regs(2).MonClr),
            MonRdEna     => tmrVote(Regs(0).MonRdEna, Regs(1).MonRdEna, Regs(2).MonRdEna),
            MonRdClr     => tmrVote(Regs(0).MonRdClr, Regs(1).MonRdClr, Regs(2).MonRdClr),
            MonRdChannel => tmrVote(Regs(0).MonRdChannel, Regs(1).MonRdChannel, Regs(2).MonRdChannel),
            CntRdPend    => tmrVote(Regs(0).CntRdPend, Regs(1).CntRdPend, Regs(2).CntRdPend),
            RbRdData     => tmrVote(Regs(0).RbRdData, Regs(1).RbRdData, Regs(2).RbRdData),
            RbRdValid    => tmrVote(Regs(0).RbRdValid, Regs(1).RbRdValid, Regs(2).RbRdValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Register bus (from the AXI-Lite slave)
    signal Rb_Addr    : tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
    signal Rb_Wr      : tmr_sl_t(Tmr_g'range);
    signal Rb_ByteEna : tmr_slv_t(Tmr_g'range)(3 downto 0);
    signal Rb_WrData  : tmr_slv_t(Tmr_g'range)(31 downto 0);
    signal Rb_Rd      : tmr_sl_t(Tmr_g'range);

    -- Monitor core taps
    signal Mon_EvtSec   : tmr_sl_t(Tmr_g'range);
    signal Mon_EvtDed   : tmr_sl_t(Tmr_g'range);
    signal Mon_RdSecCnt : tmr_slv_t(Tmr_g'range)(CounterWidth_g - 1 downto 0);
    signal Mon_RdDedCnt : tmr_slv_t(Tmr_g'range)(CounterWidth_g - 1 downto 0);
    signal Mon_RdValid  : tmr_sl_t(Tmr_g'range);

    -- Registers that drive an instance
    signal RbRdData     : tmr_slv_t(Tmr_g'range)(31 downto 0);
    signal RbRdValid    : tmr_sl_t(Tmr_g'range);
    signal MonClr       : tmr_sl_t(Tmr_g'range);
    signal MonRdChannel : tmr_slv_t(Tmr_g'range)(ChannelBits_c - 1 downto 0);
    signal MonRdEna     : tmr_sl_t(Tmr_g'range);
    signal MonRdClr     : tmr_sl_t(Tmr_g'range);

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
        report "osh_ft_ecc_monitor_axi_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert 2**AxiAddrWidth_g >= CntBaseByte_c + 4 * Channels_g
        report errorMessage(EntityName_c, "AxiAddrWidth_g does not cover the register map " &
               "(increase AxiAddrWidth_g or reduce Channels_g).")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v       : TwoProcess_r;
            variable WordAddr_v : natural;
        begin
            c := r_vote(copy);
            v := c;

            -- Pulse defaults
            v.MonClr    := '0';
            v.MonRdEna  := '0';
            v.MonRdClr  := '0';
            v.RbRdValid := '0';

            WordAddr_v := fromUslv(Rb_Addr(copy)(AxiAddrWidth_g - 1 downto 2));

            -- Write decode
            if Rb_Wr(copy) = '1' then
                if WordAddr_v = CtrlWord_c then
                    -- CTRL.CLR_ALL: global clear strobe
                    if Rb_WrData(copy)(0) = '1' then
                        v.MonClr := '1';
                    end if;
                elsif WordAddr_v = IrqStatusWord_c then
                    -- Write-one-to-clear
                    v.IrqStatus := c.IrqStatus and (not Rb_WrData(copy)(1 downto 0));
                elsif WordAddr_v = IrqEnaWord_c then
                    v.IrqEna := Rb_WrData(copy)(1 downto 0);
                elsif (WordAddr_v >= CntBaseWord_c) and (WordAddr_v < CntBaseWord_c + Channels_g) then
                    -- Any write to a counter word clears the addressed channel. Implemented as a
                    -- read-and-clear on the core's read port; the read data is discarded
                    -- (CntRdPend stays '0').
                    v.MonRdEna     := '1';
                    v.MonRdClr     := '1';
                    v.MonRdChannel := toUslv(WordAddr_v - CntBaseWord_c, ChannelBits_c);
                end if;
            -- Writes to read-only or unmapped words are ignored (the AXI response is OKAY)
            end if;

            -- Read decode. Unmapped addresses are intentionally not acknowledged: the AXI-Lite slave
            -- signals an error to the master via its read timeout.
            if Rb_Rd(copy) = '1' then
                if WordAddr_v = InfoWord_c then
                    v.RbRdData  := Info_c;
                    v.RbRdValid := '1';
                elsif WordAddr_v = CtrlWord_c then
                    v.RbRdData  := (others => '0');
                    v.RbRdValid := '1';
                elsif WordAddr_v = IrqStatusWord_c then
                    v.RbRdData             := (others => '0');
                    v.RbRdData(1 downto 0) := c.IrqStatus;
                    v.RbRdValid            := '1';
                elsif WordAddr_v = IrqEnaWord_c then
                    v.RbRdData             := (others => '0');
                    v.RbRdData(1 downto 0) := c.IrqEna;
                    v.RbRdValid            := '1';
                elsif (WordAddr_v >= CntBaseWord_c) and (WordAddr_v < CntBaseWord_c + Channels_g) then
                    -- Counter read through the core's read port (response arrives via CntRdPend)
                    v.MonRdEna     := '1';
                    v.MonRdChannel := toUslv(WordAddr_v - CntBaseWord_c, ChannelBits_c);
                    v.CntRdPend    := '1';
                end if;
            end if;

            -- Counter read response: [15:0] SEC counter, [31:16] DED counter (zero-extended)
            if (c.CntRdPend = '1') and (Mon_RdValid(copy) = '1') then
                v.RbRdData                                    := (others => '0');
                v.RbRdData(CounterWidth_g - 1 downto 0)       := Mon_RdSecCnt(copy);
                v.RbRdData(16 + CounterWidth_g - 1 downto 16) := Mon_RdDedCnt(copy);
                v.RbRdValid                                   := '1';
                v.CntRdPend                                   := '0';
            end if;

            -- IRQ latching: a set in the same cycle as a W1C wins (no lost events)
            if Mon_EvtSec(copy) = '1' then
                v.IrqStatus(0) := '1';
            end if;
            if Mon_EvtDed(copy) = '1' then
                v.IrqStatus(1) := '1';
            end if;

            -- Registered interrupt output
            if unsigned(v.IrqStatus and v.IrqEna) /= 0 then
                v.Irq := '1';
            else
                v.Irq := '0';
            end if;

            r_next(copy) <= v;
        end process;

        -- Outputs
        Irq(copy) <= r_vote(copy).Irq;

        RbRdData(copy)  <= r_vote(copy).RbRdData;
        RbRdValid(copy) <= r_vote(copy).RbRdValid;

        MonClr(copy)       <= r_vote(copy).MonClr;
        MonRdChannel(copy) <= r_vote(copy).MonRdChannel;
        MonRdEna(copy)     <= r_vote(copy).MonRdEna;
        MonRdClr(copy)     <= r_vote(copy).MonRdClr;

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
                    r(i).IrqStatus <= (others => '0');
                    r(i).IrqEna    <= (others => '0');
                    r(i).Irq       <= '0';
                    r(i).MonClr    <= '0';
                    r(i).MonRdEna  <= '0';
                    r(i).MonRdClr  <= '0';
                    r(i).CntRdPend <= '0';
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
            S_AxiLite_BValid  => S_AxiLite_BValid,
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

    -- *** Monitor Core ***
    i_monitor : entity work.osh_ft_ecc_monitor_core
        generic map (
            Channels_g     => Channels_g,
            CounterWidth_g => CounterWidth_g,
            Tmr_g          => Tmr_g
        )
        port map (
            Clk        => Clk,
            Rst        => Rst,
            Clr        => MonClr,
            In_EccSec  => In_EccSec,
            In_EccDed  => In_EccDed,
            In_Valid   => In_Valid,
            DedSticky  => open,
            Evt_Sec    => Mon_EvtSec,
            Evt_Ded    => Mon_EvtDed,
            Rd_Channel => MonRdChannel,
            Rd_Ena     => MonRdEna,
            Rd_Clr     => MonRdClr,
            Rd_SecCnt  => Mon_RdSecCnt,
            Rd_DedCnt  => Mon_RdDedCnt,
            Rd_Valid   => Mon_RdValid
        );

end architecture;
