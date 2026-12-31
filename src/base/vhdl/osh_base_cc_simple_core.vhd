---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic clock crossing that allows passing single samples of data
-- from one clock domain to another. It only works if sample rates are significantly
-- lower than the clock speed of both domains.
--
-- Documentation: doc/base/osh_base_cc_simple.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_cc_simple of Open Logic.
-- Wrappers:
--   osh_base_cc_simple               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_cc_simple_dtmr          ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_cc_simple_core is
    generic (
        Width_g      : positive              := 1;
        SyncStages_g : positive range 2 to 4 := 2;
        Tmr_g        : tmr_mode_t            := TmrNone_c
    );
    port (
        In_Clk     : in    std_logic;
        In_RstIn   : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        In_RstOut  : out   tmr_sl_t(Tmr_g'range);
        In_Data    : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Valid   : in    tmr_sl_t(Tmr_g'range);
        Out_Clk    : in    std_logic;
        Out_RstIn  : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_RstOut : out   tmr_sl_t(Tmr_g'range);
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Valid  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture struct of osh_base_cc_simple_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Two Process Method
    -- The names DataLatchIn and Out_Data_Sig are used in the constraints file.
    type TwoProcessIn_r is record
        DataLatchIn : std_logic_vector(Width_g - 1 downto 0);
    end record;

    type TwoProcessOut_r is record
        Out_Data_Sig : std_logic_vector(Width_g - 1 downto 0);
        Valid        : std_logic;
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
            DataLatchIn => tmrVote(Regs(0).DataLatchIn, Regs(1).DataLatchIn, Regs(2).DataLatchIn)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ri      : TwoProcessIn_t(0 to RegCopies_c - 1);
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
            Out_Data_Sig => tmrVote(Regs(0).Out_Data_Sig, Regs(1).Out_Data_Sig, Regs(2).Out_Data_Sig),
            Valid        => tmrVote(Regs(0).Valid, Regs(1).Valid, Regs(2).Valid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ro      : TwoProcessOut_t(0 to RegCopies_c - 1);
    signal ro_vote : TwoProcessOut_t(Tmr_g'range);
    signal ro_next : TwoProcessOut_t(Tmr_g'range);

    -- Signals
    signal RstInI   : tmr_sl_t(Tmr_g'range);
    signal RstOutI  : tmr_sl_t(Tmr_g'range);
    signal InPulse  : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal OutPulse : tmr_slv_t(Tmr_g'range)(0 downto 0);

    -- Synthesis attributes - the names of the output registers must be available for the constraints
    attribute dont_touch of ro : signal is DontTouch_SuppressChanges_c;
    attribute keep of ro       : signal is Keep_SuppressChanges_c;

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of ri, ri_vote, ri_next : signal is Keep_c;
    attribute dont_touch of ro_vote, ro_next     : signal is Keep_c;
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
        report "osh_base_cc_simple_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

        -- *** Pulse Crossing ***
        InPulse(copy)(0) <= In_Valid(copy);

        In_RstOut(copy)  <= RstInI(copy);
        Out_RstOut(copy) <= RstOutI(copy);

        -- *** Input Side ***
        p_comb_in : process (all) is
            variable c, v : TwoProcessIn_r;
        begin
            c := ri_vote(copy);
            v := c;

            if In_Valid(copy) = '1' then
                v.DataLatchIn := In_Data(copy);
            end if;

            ri_next(copy) <= v;
        end process;

        -- *** Output Side ***
        -- The input data is stable when the pulse arrives
        p_comb_out : process (all) is
            variable c, v : TwoProcessOut_r;
        begin
            c := ro_vote(copy);
            v := c;

            v.Valid := OutPulse(copy)(0);
            if OutPulse(copy)(0) = '1' then
                v.Out_Data_Sig := ri_vote(copy).DataLatchIn;
            end if;

            ro_next(copy) <= v;
        end process;

        Out_Data(copy)  <= ro_vote(copy).Out_Data_Sig;
        Out_Valid(copy) <= ro_vote(copy).Valid;

    end generate;

    i_pulse_cc : entity work.osh_base_cc_pulse_core
        generic map (
            NumPulses_g  => 1,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk     => In_Clk,
            In_RstIn   => In_RstIn,
            In_RstOut  => RstInI,
            In_Pulse   => InPulse,
            Out_Clk    => Out_Clk,
            Out_RstIn  => Out_RstIn,
            Out_RstOut => RstOutI,
            Out_Pulse  => OutPulse
        );

    g_reg_in : for i in ri'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_in : process (In_Clk) is
        begin
            if rising_edge(In_Clk) then
                ri(i) <= ri_next(Src_c);
            end if;
        end process;

    end generate;

    g_reg_out : for i in ro'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_out : process (Out_Clk) is
        begin
            if rising_edge(Out_Clk) then
                ro(i) <= ro_next(Src_c);
                if RstOutI(Src_c) = '1' then
                    ro(i).Valid <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;
