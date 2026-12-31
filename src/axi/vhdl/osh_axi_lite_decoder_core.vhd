---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity connects one AXI4-Lite master to Ports_g AXI4-Lite slaves. Every slave port owns
-- an address window of 2**PortAddrWidth_g bytes, selected by the address bits above the window.
-- Accesses to an address without slave port are answered with DECERR.
--
-- Documentation: doc/axi/osh_axi_lite_decoder.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_axi_lite_decoder of Open Logic.
-- Wrappers:
--   osh_axi_lite_decoder             plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_axi_lite_decoder_dtmr        ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_axi_pkg_protocol.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_axi_lite_decoder_core is
    generic (
        AxiAddrWidth_g  : positive   := 32;
        AxiDataWidth_g  : positive   := 32;
        Ports_g         : positive   := 4;
        PortAddrWidth_g : positive   := 16;
        Tmr_g           : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Signals
        Clk               : in    std_logic;
        Rst               : in    tmr_sl_t(Tmr_g'range);
        -- AXI-Lite Slave Interface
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
        S_AxiLite_WStrb   : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g / 8 - 1 downto 0);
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
        -- AXI-Lite Master Interfaces (port p in the slice of index p)
        -- AR channel
        M_AxiLite_ArAddr  : out   tmr_slv_t(Tmr_g'range)(Ports_g * PortAddrWidth_g - 1 downto 0);
        M_AxiLite_ArValid : out   tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        M_AxiLite_ArReady : in    tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        -- AW channel
        M_AxiLite_AwAddr  : out   tmr_slv_t(Tmr_g'range)(Ports_g * PortAddrWidth_g - 1 downto 0);
        M_AxiLite_AwValid : out   tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        M_AxiLite_AwReady : in    tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        -- W channel
        M_AxiLite_WData   : out   tmr_slv_t(Tmr_g'range)(Ports_g * AxiDataWidth_g - 1 downto 0);
        M_AxiLite_WStrb   : out   tmr_slv_t(Tmr_g'range)(Ports_g * AxiDataWidth_g / 8 - 1 downto 0);
        M_AxiLite_WValid  : out   tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        M_AxiLite_WReady  : in    tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        -- B channel
        M_AxiLite_BResp   : in    tmr_slv_t(Tmr_g'range)(Ports_g * 2 - 1 downto 0);
        M_AxiLite_BValid  : in    tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        M_AxiLite_BReady  : out   tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        -- R channel
        M_AxiLite_RData   : in    tmr_slv_t(Tmr_g'range)(Ports_g * AxiDataWidth_g - 1 downto 0);
        M_AxiLite_RResp   : in    tmr_slv_t(Tmr_g'range)(Ports_g * 2 - 1 downto 0);
        M_AxiLite_RValid  : in    tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0);
        M_AxiLite_RReady  : out   tmr_slv_t(Tmr_g'range)(Ports_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_axi_lite_decoder_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string  := "osh_axi_lite_decoder";
    constant IdxBits_c    : natural := log2ceil(Ports_g);
    constant StrbWidth_c  : natural := AxiDataWidth_g / 8;

    -- *** Types ***
    type WrFsm_t is (WrCollect_s, WrMaster_s, WrResp_s, WrSlaveResp_s);
    type RdFsm_t is (RdAddr_s, RdMaster_s, RdData_s, RdSlaveResp_s);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        -- Write
        WrFsm    : WrFsm_t;
        AwReady  : std_logic;
        WReady   : std_logic;
        WrAddr   : std_logic_vector(PortAddrWidth_g - 1 downto 0);
        WrData   : std_logic_vector(AxiDataWidth_g - 1 downto 0);
        WrStrb   : std_logic_vector(StrbWidth_c - 1 downto 0);
        WrPort   : natural range 0 to Ports_g - 1;
        WrMapped : std_logic;
        MAwValid : std_logic_vector(Ports_g - 1 downto 0);
        MWValid  : std_logic_vector(Ports_g - 1 downto 0);
        MBReady  : std_logic_vector(Ports_g - 1 downto 0);
        SBValid  : std_logic;
        SBResp   : std_logic_vector(1 downto 0);
        -- Read
        RdFsm    : RdFsm_t;
        ArReady  : std_logic;
        RdAddr   : std_logic_vector(PortAddrWidth_g - 1 downto 0);
        RdPort   : natural range 0 to Ports_g - 1;
        MArValid : std_logic_vector(Ports_g - 1 downto 0);
        MRReady  : std_logic_vector(Ports_g - 1 downto 0);
        SRValid  : std_logic;
        SRData   : std_logic_vector(AxiDataWidth_g - 1 downto 0);
        SRResp   : std_logic_vector(1 downto 0);
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : WrFsm_t) return WrFsm_t is
    begin
        return WrFsm_t'val(tmrVote(WrFsm_t'pos(a), WrFsm_t'pos(b), WrFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : RdFsm_t) return RdFsm_t is
    begin
        return RdFsm_t'val(tmrVote(RdFsm_t'pos(a), RdFsm_t'pos(b), RdFsm_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            WrFsm    => tmrVote(Regs(0).WrFsm, Regs(1).WrFsm, Regs(2).WrFsm),
            AwReady  => tmrVote(Regs(0).AwReady, Regs(1).AwReady, Regs(2).AwReady),
            WReady   => tmrVote(Regs(0).WReady, Regs(1).WReady, Regs(2).WReady),
            WrAddr   => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
            WrData   => tmrVote(Regs(0).WrData, Regs(1).WrData, Regs(2).WrData),
            WrStrb   => tmrVote(Regs(0).WrStrb, Regs(1).WrStrb, Regs(2).WrStrb),
            WrPort   => tmrVote(Regs(0).WrPort, Regs(1).WrPort, Regs(2).WrPort),
            WrMapped => tmrVote(Regs(0).WrMapped, Regs(1).WrMapped, Regs(2).WrMapped),
            MAwValid => tmrVote(Regs(0).MAwValid, Regs(1).MAwValid, Regs(2).MAwValid),
            MWValid  => tmrVote(Regs(0).MWValid, Regs(1).MWValid, Regs(2).MWValid),
            MBReady  => tmrVote(Regs(0).MBReady, Regs(1).MBReady, Regs(2).MBReady),
            SBValid  => tmrVote(Regs(0).SBValid, Regs(1).SBValid, Regs(2).SBValid),
            SBResp   => tmrVote(Regs(0).SBResp, Regs(1).SBResp, Regs(2).SBResp),
            RdFsm    => tmrVote(Regs(0).RdFsm, Regs(1).RdFsm, Regs(2).RdFsm),
            ArReady  => tmrVote(Regs(0).ArReady, Regs(1).ArReady, Regs(2).ArReady),
            RdAddr   => tmrVote(Regs(0).RdAddr, Regs(1).RdAddr, Regs(2).RdAddr),
            RdPort   => tmrVote(Regs(0).RdPort, Regs(1).RdPort, Regs(2).RdPort),
            MArValid => tmrVote(Regs(0).MArValid, Regs(1).MArValid, Regs(2).MArValid),
            MRReady  => tmrVote(Regs(0).MRReady, Regs(1).MRReady, Regs(2).MRReady),
            SRValid  => tmrVote(Regs(0).SRValid, Regs(1).SRValid, Regs(2).SRValid),
            SRData   => tmrVote(Regs(0).SRData, Regs(1).SRData, Regs(2).SRData),
            SRResp   => tmrVote(Regs(0).SRResp, Regs(1).SRResp, Regs(2).SRResp)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Functions ***
    -- Index of the slave port addressed (may be beyond Ports_g - 1 if Ports_g is not a power of two)
    function portIndex (Addr : std_logic_vector) return natural is
    begin
        if IdxBits_c = 0 then
            return 0;
        end if;
        return to_integer(unsigned(Addr(PortAddrWidth_g + IdxBits_c - 1 downto PortAddrWidth_g)));
    end function;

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
        report "osh_axi_lite_decoder_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
    assert AxiDataWidth_g mod 8 = 0
        report errorMessage(EntityName_c, "AxiDataWidth_g must be a multiple of 8")
        severity failure;

    assert AxiAddrWidth_g >= PortAddrWidth_g + IdxBits_c
        report errorMessage(EntityName_c, "AxiAddrWidth_g must be at least PortAddrWidth_g + log2ceil(Ports_g)")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v      : TwoProcess_r;
            variable Idx_v     : natural;
            variable AwReady_v : std_logic;
            variable WReady_v  : std_logic;
            variable BValid_v  : std_logic;
            variable BResp_v   : std_logic_vector(1 downto 0);
            variable ArReady_v : std_logic;
            variable RValid_v  : std_logic;
            variable RData_v   : std_logic_vector(AxiDataWidth_g - 1 downto 0);
            variable RResp_v   : std_logic_vector(1 downto 0);
        begin
            -- *** hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Select the inputs of the active slave ports ***
            AwReady_v := '0';
            WReady_v  := '0';
            BValid_v  := '0';
            BResp_v   := (others => '0');
            ArReady_v := '0';
            RValid_v  := '0';
            RData_v   := (others => '0');
            RResp_v   := (others => '0');

            for p in 0 to Ports_g - 1 loop
                if p = c.WrPort then
                    AwReady_v := M_AxiLite_AwReady(copy)(p);
                    WReady_v  := M_AxiLite_WReady(copy)(p);
                    BValid_v  := M_AxiLite_BValid(copy)(p);
                    BResp_v   := M_AxiLite_BResp(copy)(2 * p + 1 downto 2 * p);
                end if;
                if p = c.RdPort then
                    ArReady_v := M_AxiLite_ArReady(copy)(p);
                    RValid_v  := M_AxiLite_RValid(copy)(p);
                    RData_v   := M_AxiLite_RData(copy)((p + 1) * AxiDataWidth_g - 1 downto p * AxiDataWidth_g);
                    RResp_v   := M_AxiLite_RResp(copy)(2 * p + 1 downto 2 * p);
                end if;
            end loop;

            -- *** Write Transactions ***
            case c.WrFsm is

                when WrCollect_s =>
                    -- Accept address and data in any order
                    if c.AwReady = '1' and S_AxiLite_AwValid(copy) = '1' then
                        v.AwReady := '0';
                        v.WrAddr  := S_AxiLite_AwAddr(copy)(PortAddrWidth_g - 1 downto 0);
                        Idx_v     := portIndex(S_AxiLite_AwAddr(copy));
                        if Idx_v < Ports_g then
                            v.WrPort   := Idx_v;
                            v.WrMapped := '1';
                        else
                            v.WrPort   := 0;
                            v.WrMapped := '0';
                        end if;
                    end if;
                    if c.WReady = '1' and S_AxiLite_WValid(copy) = '1' then
                        v.WReady := '0';
                        v.WrData := S_AxiLite_WData(copy);
                        v.WrStrb := S_AxiLite_WStrb(copy);
                    end if;
                    -- Forward the transaction once both are available
                    if v.AwReady = '0' and v.WReady = '0' then
                        if v.WrMapped = '1' then
                            v.MAwValid(v.WrPort) := '1';
                            v.MWValid(v.WrPort)  := '1';
                            v.WrFsm              := WrMaster_s;
                        else
                            v.SBValid := '1';
                            v.SBResp  := AxiResp_DecErr_c;
                            v.WrFsm   := WrSlaveResp_s;
                        end if;
                    end if;

                when WrMaster_s =>
                    -- Address and data handshakes of the slave port
                    if AwReady_v = '1' then
                        v.MAwValid(c.WrPort) := '0';
                    end if;
                    if WReady_v = '1' then
                        v.MWValid(c.WrPort) := '0';
                    end if;
                    if v.MAwValid(c.WrPort) = '0' and v.MWValid(c.WrPort) = '0' then
                        v.MBReady(c.WrPort) := '1';
                        v.WrFsm             := WrResp_s;
                    end if;

                when WrResp_s =>
                    -- Response of the slave port
                    if BValid_v = '1' then
                        v.MBReady(c.WrPort) := '0';
                        v.SBValid           := '1';
                        v.SBResp            := BResp_v;
                        v.WrFsm             := WrSlaveResp_s;
                    end if;

                when WrSlaveResp_s =>
                    -- Response to the master
                    if S_AxiLite_BReady(copy) = '1' then
                        v.SBValid := '0';
                        v.AwReady := '1';
                        v.WReady  := '1';
                        v.WrFsm   := WrCollect_s;
                    end if;

                -- coverage off
                when others => v.WrFsm := WrCollect_s; -- unreachable code
                -- coverage on

            end case;

            -- *** Read Transactions ***
            case c.RdFsm is

                when RdAddr_s =>
                    -- Accept the address
                    if c.ArReady = '1' and S_AxiLite_ArValid(copy) = '1' then
                        v.ArReady := '0';
                        v.RdAddr  := S_AxiLite_ArAddr(copy)(PortAddrWidth_g - 1 downto 0);
                        Idx_v     := portIndex(S_AxiLite_ArAddr(copy));
                        if Idx_v < Ports_g then
                            v.RdPort          := Idx_v;
                            v.MArValid(Idx_v) := '1';
                            v.RdFsm           := RdMaster_s;
                        else
                            v.RdPort  := 0;
                            v.SRValid := '1';
                            v.SRData  := (others => '0');
                            v.SRResp  := AxiResp_DecErr_c;
                            v.RdFsm   := RdSlaveResp_s;
                        end if;
                    end if;

                when RdMaster_s =>
                    -- Address handshake of the slave port
                    if ArReady_v = '1' then
                        v.MArValid(c.RdPort) := '0';
                        v.MRReady(c.RdPort)  := '1';
                        v.RdFsm              := RdData_s;
                    end if;

                when RdData_s =>
                    -- Read data of the slave port
                    if RValid_v = '1' then
                        v.MRReady(c.RdPort) := '0';
                        v.SRValid           := '1';
                        v.SRData            := RData_v;
                        v.SRResp            := RResp_v;
                        v.RdFsm             := RdSlaveResp_s;
                    end if;

                when RdSlaveResp_s =>
                    -- Read data to the master
                    if S_AxiLite_RReady(copy) = '1' then
                        v.SRValid := '0';
                        v.ArReady := '1';
                        v.RdFsm   := RdAddr_s;
                    end if;

                -- coverage off
                when others => v.RdFsm := RdAddr_s; -- unreachable code
                -- coverage on

            end case;

            -- *** Assign to signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Outputs
        -------------------------------------------------------------------------------------------
        S_AxiLite_ArReady(copy) <= r_vote(copy).ArReady;
        S_AxiLite_AwReady(copy) <= r_vote(copy).AwReady;
        S_AxiLite_WReady(copy)  <= r_vote(copy).WReady;
        S_AxiLite_BResp(copy)   <= r_vote(copy).SBResp;
        S_AxiLite_BValid(copy)  <= r_vote(copy).SBValid;
        S_AxiLite_RData(copy)   <= r_vote(copy).SRData;
        S_AxiLite_RResp(copy)   <= r_vote(copy).SRResp;
        S_AxiLite_RValid(copy)  <= r_vote(copy).SRValid;

        M_AxiLite_ArValid(copy) <= r_vote(copy).MArValid;
        M_AxiLite_AwValid(copy) <= r_vote(copy).MAwValid;
        M_AxiLite_WValid(copy)  <= r_vote(copy).MWValid;
        M_AxiLite_BReady(copy)  <= r_vote(copy).MBReady;
        M_AxiLite_RReady(copy)  <= r_vote(copy).MRReady;

        g_ports : for p in 0 to Ports_g - 1 generate
            M_AxiLite_ArAddr(copy)((p + 1) * PortAddrWidth_g - 1 downto p * PortAddrWidth_g) <= r_vote(copy).RdAddr;
            M_AxiLite_AwAddr(copy)((p + 1) * PortAddrWidth_g - 1 downto p * PortAddrWidth_g) <= r_vote(copy).WrAddr;
            M_AxiLite_WData(copy)((p + 1) * AxiDataWidth_g - 1 downto p * AxiDataWidth_g)    <= r_vote(copy).WrData;
            M_AxiLite_WStrb(copy)((p + 1) * StrbWidth_c - 1 downto p * StrbWidth_c)          <= r_vote(copy).WrStrb;
        end generate;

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
                    r(i).WrFsm    <= WrCollect_s;
                    r(i).AwReady  <= '1';
                    r(i).WReady   <= '1';
                    r(i).WrPort   <= 0;
                    r(i).MAwValid <= (others => '0');
                    r(i).MWValid  <= (others => '0');
                    r(i).MBReady  <= (others => '0');
                    r(i).SBValid  <= '0';
                    r(i).RdFsm    <= RdAddr_s;
                    r(i).ArReady  <= '1';
                    r(i).RdPort   <= 0;
                    r(i).MArValid <= (others => '0');
                    r(i).MRReady  <= (others => '0');
                    r(i).SRValid  <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;
