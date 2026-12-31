---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic clock crossing that allows passing of data with the
-- commonly used Valid/Ready handshake.
-- The clock crossing is not meant to achieve high-performance but to be
-- simple and safe.
--
-- Documentation: doc/base/osh_base_cc_handshake.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_cc_handshake of Open Logic.
-- Wrappers:
--   osh_base_cc_handshake            plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_cc_handshake_dtmr       ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_cc_handshake_core is
    generic (
        Width_g         : positive;
        ReadyRstState_g : std_logic             := '1';
        SyncStages_g    : positive range 2 to 4 := 2;
        Tmr_g           : tmr_mode_t            := TmrNone_c
    );
    port (
        In_Clk     : in    std_logic;
        In_RstIn   : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        In_RstOut  : out   tmr_sl_t(Tmr_g'range);
        In_Data    : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Valid   : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready   : out   tmr_sl_t(Tmr_g'range);
        Out_Clk    : in    std_logic;
        Out_RstIn  : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_RstOut : out   tmr_sl_t(Tmr_g'range);
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Valid  : out   tmr_sl_t(Tmr_g'range);
        Out_Ready  : in    tmr_sl_t(Tmr_g'range) := (others => '1')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_cc_handshake_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Two Process Method
    type TwoProcessIn_r is record
        Latched : std_logic;
    end record;

    type TwoProcessOut_r is record
        Latched : std_logic;
    end record;

    type TwoProcessIn_t is array (natural range <>) of TwoProcessIn_r;

    function vote (
        Regs   : TwoProcessIn_t;
        Bypass : std_logic) return TwoProcessIn_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Latched => tmrVote(Regs(0).Latched, Regs(1).Latched, Regs(2).Latched)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ri      : TwoProcessIn_t(0 to RegCopies_c - 1) := (others => (Latched => '0'));
    signal ri_vote : TwoProcessIn_t(Tmr_g'range);
    signal ri_next : TwoProcessIn_t(Tmr_g'range);

    type TwoProcessOut_t is array (natural range <>) of TwoProcessOut_r;

    function vote (
        Regs   : TwoProcessOut_t;
        Bypass : std_logic) return TwoProcessOut_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Latched => tmrVote(Regs(0).Latched, Regs(1).Latched, Regs(2).Latched)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ro      : TwoProcessOut_t(0 to RegCopies_c - 1) := (others => (Latched => '0'));
    signal ro_vote : TwoProcessOut_t(Tmr_g'range);
    signal ro_next : TwoProcessOut_t(Tmr_g'range);

    -- Input side signals
    signal RstInI        : tmr_sl_t(Tmr_g'range);
    signal InReady       : tmr_sl_t(Tmr_g'range);
    signal InTransaction : tmr_sl_t(Tmr_g'range);
    signal InAck         : tmr_slv_t(Tmr_g'range)(0 downto 0);

    -- Output side signals
    signal RstOutI        : tmr_sl_t(Tmr_g'range);
    signal OutTransaction : tmr_sl_t(Tmr_g'range);
    signal OutValid       : tmr_sl_t(Tmr_g'range);
    signal OutAck         : tmr_slv_t(Tmr_g'range)(0 downto 0);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of ri, ri_vote, ri_next : signal is Keep_c;
    attribute dont_touch of ro, ro_vote, ro_next : signal is Keep_c;
    attribute preserve of ri                     : signal is Keep_c;
    attribute preserve of ro                     : signal is Keep_c;
    attribute dont_merge of ri                   : signal is Keep_c;
    attribute dont_merge of ro                   : signal is Keep_c;
    attribute syn_preserve of ri                 : signal is KeepInt_c;
    attribute syn_preserve of ro                 : signal is KeepInt_c;
    attribute syn_keep of ri_vote, ri_next       : signal is KeepInt_c;
    attribute syn_keep of ro_vote, ro_next       : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_cc_handshake_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        ri_vote(copy) <= vote(ri, Bypass(copy));
        ro_vote(copy) <= vote(ro, Bypass(copy));

        -- *** Input Side ***
        InReady(copy) <= (not ri_vote(copy).Latched) or InAck(copy)(0) when ReadyRstState_g = '1' else
                         ((not ri_vote(copy).Latched) or InAck(copy)(0)) and (not RstInI(copy));

        InTransaction(copy) <= In_Valid(copy) and InReady(copy);
        In_Ready(copy)      <= InReady(copy);
        In_RstOut(copy)     <= RstInI(copy);

        p_comb_in : process (all) is
            variable c, v : TwoProcessIn_r;
        begin
            c := ri_vote(copy);
            v := c;

            if InAck(copy)(0) = '1' then
                v.Latched := '0';
            end if;
            if InTransaction(copy) = '1' then
                v.Latched := '1';
            end if;

            ri_next(copy) <= v;
        end process;

        -- *** Output Side ***
        OutValid(copy)   <= OutTransaction(copy) or ro_vote(copy).Latched;
        OutAck(copy)(0)  <= OutValid(copy) and Out_Ready(copy);
        Out_Valid(copy)  <= OutValid(copy);
        Out_RstOut(copy) <= RstOutI(copy);

        p_comb_out : process (all) is
            variable c, v : TwoProcessOut_r;
        begin
            c := ro_vote(copy);
            v := c;

            if OutTransaction(copy) = '1' and Out_Ready(copy) = '0' then
                v.Latched := '1';
            elsif Out_Ready(copy) = '1' then
                v.Latched := '0';
            end if;

            ro_next(copy) <= v;
        end process;

    end generate;

    g_reg_in : for i in ri'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_in : process (In_Clk) is
        begin
            if rising_edge(In_Clk) then
                ri(i) <= ri_next(Src_c);
                if RstInI(Src_c) = '1' then
                    ri(i).Latched <= '0';
                end if;
            end if;
        end process;

    end generate;

    -- *** Clock Crossings ***
    i_scc : entity work.osh_base_cc_simple_core
        generic map (
            Width_g      => Width_g,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk     => In_Clk,
            In_RstIn   => In_RstIn,
            In_RstOut  => RstInI,
            In_Data    => In_Data,
            In_Valid   => InTransaction,
            Out_Clk    => Out_Clk,
            Out_RstIn  => Out_RstIn,
            Out_RstOut => RstOutI,
            Out_Data   => Out_Data,
            Out_Valid  => OutTransaction
        );

    i_bcc : entity work.osh_base_cc_pulse_core
        generic map (
            NumPulses_g  => 1,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk    => Out_Clk,
            In_RstIn  => RstOutI,
            In_Pulse  => OutAck,
            Out_Clk   => In_Clk,
            Out_RstIn => RstInI,
            Out_Pulse => InAck
        );

    g_reg_out : for i in ro'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_out : process (Out_Clk) is
        begin
            if rising_edge(Out_Clk) then
                ro(i) <= ro_next(Src_c);
                if RstOutI(Src_c) = '1' then
                    ro(i).Latched <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;
