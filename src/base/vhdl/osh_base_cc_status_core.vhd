---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic clock crossing that allows passing of static-data
-- (i.e. data that is not sample based) from one clock domain to another. This
-- entity ensures that the data is passed correctly at some point of time but
-- it does not specify an exact sample point.
-- The main use cause of this entity is to pass status information or configuration
-- register values between clock domains.
--
-- Documentation: doc/base/osh_base_cc_status.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_cc_status of Open Logic.
-- Wrappers:
--   osh_base_cc_status               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_cc_status_dtmr          ports with suffix _0/_1/_2, distributed TMR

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
entity osh_base_cc_status_core is
    generic (
        Width_g      : positive;
        SyncStages_g : positive range 2 to 4 := 2;
        Tmr_g        : tmr_mode_t            := TmrNone_c
    );
    port (
        In_Clk     : in    std_logic;
        In_RstIn   : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        In_RstOut  : out   tmr_sl_t(Tmr_g'range);
        In_Data    : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Clk    : in    std_logic;
        Out_RstIn  : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_RstOut : out   tmr_sl_t(Tmr_g'range);
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_cc_status_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Two Process Method
    type TwoProcess_r is record
        Started : std_logic;
        Valid   : std_logic;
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
            Started => tmrVote(Regs(0).Started, Regs(1).Started, Regs(2).Started),
            Valid   => tmrVote(Regs(0).Valid, Regs(1).Valid, Regs(2).Valid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1) := (others => (Started => '0', Valid => '0'));
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Signals
    signal RstInI  : tmr_sl_t(Tmr_g'range);
    signal RstOutI : tmr_sl_t(Tmr_g'range);
    signal VldIn   : tmr_sl_t(Tmr_g'range);
    signal VldOut  : tmr_sl_t(Tmr_g'range);
    signal PulseFb : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal VldFb   : tmr_slv_t(Tmr_g'range)(0 downto 0);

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
        report "osh_base_cc_status_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

        -- *** Transaction Generation ***
        -- The first transaction is started after reset, all others when the previous one arrived
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            v.Valid := VldFb(copy)(0);
            if c.Started = '0' then
                v.Valid   := '1';
                v.Started := '1';
            end if;

            r_next(copy) <= v;
        end process;

        VldIn(copy)      <= r_vote(copy).Valid;
        PulseFb(copy)(0) <= VldOut(copy);
        In_RstOut(copy)  <= RstInI(copy);
        Out_RstOut(copy) <= RstOutI(copy);

    end generate;

    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (In_Clk) is
        begin
            if rising_edge(In_Clk) then
                r(i) <= r_next(Src_c);
                if RstInI(Src_c) = '1' then
                    r(i).Started <= '0';
                    r(i).Valid   <= '0';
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
            In_Valid   => VldIn,
            Out_Clk    => Out_Clk,
            Out_RstIn  => Out_RstIn,
            Out_RstOut => RstOutI,
            Out_Data   => Out_Data,
            Out_Valid  => VldOut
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
            In_Pulse  => PulseFb,
            Out_Clk   => In_Clk,
            Out_RstIn => RstInI,
            Out_Pulse => VldFb
        );

end architecture;
