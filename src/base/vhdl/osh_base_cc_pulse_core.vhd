---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic clock crossing that allows passing pulses from one clock
-- domain to another. The pulse frequency must be significantly lower than then
-- slower clock speed.
-- Note that this entity only ensures that all pulses are transferred but not
-- that pulses arriving in the same clock cycle are transmitted in the same
-- clock cycle.
--
-- Documentation: doc/base/osh_base_cc_pulse.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_cc_pulse of Open Logic.
-- Wrappers:
--   osh_base_cc_pulse                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_cc_pulse_dtmr           ports with suffix _0/_1/_2, distributed TMR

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
entity osh_base_cc_pulse_core is
    generic (
        NumPulses_g  : positive              := 1;
        SyncStages_g : positive range 2 to 4 := 2;
        Tmr_g        : tmr_mode_t            := TmrNone_c
    );
    port (
        In_Clk     : in    std_logic;
        In_RstIn   : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        In_RstOut  : out   tmr_sl_t(Tmr_g'range);
        In_Pulse   : in    tmr_slv_t(Tmr_g'range)(NumPulses_g - 1 downto 0);
        Out_Clk    : in    std_logic;
        Out_RstIn  : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_RstOut : out   tmr_sl_t(Tmr_g'range);
        Out_Pulse  : out   tmr_slv_t(Tmr_g'range)(NumPulses_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_cc_pulse_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Two Process Method
    type TwoProcessIn_r is record
        Toggle : std_logic_vector(NumPulses_g - 1 downto 0);
    end record;

    type TwoProcessOut_r is record
        ToggleLast : std_logic_vector(NumPulses_g - 1 downto 0);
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
            Toggle => tmrVote(Regs(0).Toggle, Regs(1).Toggle, Regs(2).Toggle)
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
            ToggleLast => tmrVote(Regs(0).ToggleLast, Regs(1).ToggleLast, Regs(2).ToggleLast)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ro      : TwoProcessOut_t(0 to RegCopies_c - 1);
    signal ro_vote : TwoProcessOut_t(Tmr_g'range);
    signal ro_next : TwoProcessOut_t(Tmr_g'range);

    -- Signals
    signal RstInI    : tmr_sl_t(Tmr_g'range);
    signal RstOutI   : tmr_sl_t(Tmr_g'range);
    signal ToggleIn  : tmr_slv_t(Tmr_g'range)(NumPulses_g - 1 downto 0);
    signal ToggleOut : tmr_slv_t(Tmr_g'range)(NumPulses_g - 1 downto 0);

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
        report "osh_base_cc_pulse_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Reset Crossing ***
    i_rst : entity work.osh_base_cc_reset_core
        generic map (
            SyncStages_g => 2,
            Tmr_g        => Tmr_g
        )
        port map (
            A_Clk    => In_Clk,
            A_RstIn  => In_RstIn,
            A_RstOut => RstInI,
            B_Clk    => Out_Clk,
            B_RstIn  => Out_RstIn,
            B_RstOut => RstOutI
        );

    g_copy : for copy in Tmr_g'range generate

        ri_vote(copy) <= vote(ri, Bypass(copy));
        ro_vote(copy) <= vote(ro, Bypass(copy));

        In_RstOut(copy)  <= RstInI(copy);
        Out_RstOut(copy) <= RstOutI(copy);

        -- *** Input Side ***
        -- Every pulse toggles the signal that crosses the clock domain
        ToggleIn(copy)       <= ri_vote(copy).Toggle xor In_Pulse(copy);
        ri_next(copy).Toggle <= ToggleIn(copy);

        -- *** Output Side ***
        Out_Pulse(copy)          <= ro_vote(copy).ToggleLast xor ToggleOut(copy);
        ro_next(copy).ToggleLast <= ToggleOut(copy);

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
                    ri(i).Toggle <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

    -- *** Synchronizer ***
    i_sync : entity work.osh_base_cc_bits_core
        generic map (
            Width_g      => NumPulses_g,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk   => In_Clk,
            In_Rst   => RstInI,
            In_Data  => ToggleIn,
            Out_Clk  => Out_Clk,
            Out_Rst  => RstOutI,
            Out_Data => ToggleOut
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
                    ro(i).ToggleLast <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

end architecture;
