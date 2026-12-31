---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a clock crossing between two synchronous clocks where
-- the output clock period is an integer multiple of the input clock period
-- (input clock frequency is an integer multiple of the output clock frequency).
--
-- Documentation: doc/base/osh_base_cc_xn2n.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_cc_xn2n of Open Logic.
-- Wrappers:
--   osh_base_cc_xn2n                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_cc_xn2n_dtmr            ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_cc_xn2n_core is
    generic (
        Width_g      : positive;
        SyncStages_g : positive range 2 to 4 := 2;
        Tmr_g        : tmr_mode_t            := TmrNone_c
    );
    port (
        In_Clk     : in    std_logic;
        In_RstIn   : in    tmr_sl_t(Tmr_g'range);
        In_RstOut  : out   tmr_sl_t(Tmr_g'range);
        In_Valid   : in    tmr_sl_t(Tmr_g'range);
        In_Ready   : out   tmr_sl_t(Tmr_g'range);
        In_Data    : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Clk    : in    std_logic;
        Out_RstIn  : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_RstOut : out   tmr_sl_t(Tmr_g'range);
        Out_Valid  : out   tmr_sl_t(Tmr_g'range);
        Out_Ready  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_cc_xn2n_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Two Process Method
    type TwoProcessIn_r is record
        Cnt      : unsigned(1 downto 0);
        Data     : std_logic_vector(Width_g - 1 downto 0);
        DataLast : std_logic_vector(Width_g - 1 downto 0);
    end record;

    type TwoProcessOut_r is record
        Cnt   : unsigned(1 downto 0);
        Data  : std_logic_vector(Width_g - 1 downto 0);
        Valid : std_logic;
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
            Cnt      => tmrVote(Regs(0).Cnt, Regs(1).Cnt, Regs(2).Cnt),
            Data     => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
            DataLast => tmrVote(Regs(0).DataLast, Regs(1).DataLast, Regs(2).DataLast)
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
            Cnt   => tmrVote(Regs(0).Cnt, Regs(1).Cnt, Regs(2).Cnt),
            Data  => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
            Valid => tmrVote(Regs(0).Valid, Regs(1).Valid, Regs(2).Valid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ro      : TwoProcessOut_t(0 to RegCopies_c - 1);
    signal ro_vote : TwoProcessOut_t(Tmr_g'range);
    signal ro_next : TwoProcessOut_t(Tmr_g'range);

    -- Resets
    signal InRstInt  : tmr_sl_t(Tmr_g'range);
    signal OutRstInt : tmr_sl_t(Tmr_g'range);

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
        report "osh_base_cc_xn2n_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
        In_Ready(copy) <= '1' when (ri_vote(copy).Cnt - ro_vote(copy).Cnt /= 2) and (InRstInt(copy) = '0') else '0';

        p_comb_in : process (all) is
            variable c, v : TwoProcessIn_r;
        begin
            c := ri_vote(copy);
            v := c;

            if In_Valid(copy) = '1' and c.Cnt - ro_vote(copy).Cnt /= 2 then
                v.Cnt      := c.Cnt + 1;
                v.Data     := In_Data(copy);
                v.DataLast := c.Data;
            end if;

            ri_next(copy) <= v;
        end process;

        -- *** Output Side ***
        p_comb_out : process (all) is
            variable c, v : TwoProcessOut_r;
        begin
            c := ro_vote(copy);
            v := c;

            if c.Valid = '1' and Out_Ready(copy) = '1' then
                v.Valid := '0';
            end if;
            if ri_vote(copy).Cnt /= c.Cnt and (c.Valid = '0' or Out_Ready(copy) = '1') then
                if ri_vote(copy).Cnt - c.Cnt = 1 then
                    v.Data := ri_vote(copy).Data;
                else
                    v.Data := ri_vote(copy).DataLast;
                end if;
                v.Valid := '1';
                v.Cnt   := c.Cnt + 1;
            end if;

            ro_next(copy) <= v;
        end process;

        Out_Data(copy)  <= ro_vote(copy).Data;
        Out_Valid(copy) <= ro_vote(copy).Valid;

        In_RstOut(copy)  <= InRstInt(copy);
        Out_RstOut(copy) <= OutRstInt(copy);

    end generate;

    -- *** Registers ***
    g_reg_in : for i in ri'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_in : process (In_Clk) is
        begin
            if rising_edge(In_Clk) then
                ri(i) <= ri_next(Src_c);
                if InRstInt(Src_c) = '1' then
                    ri(i).Cnt <= (others => '0');
                end if;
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
                if OutRstInt(Src_c) = '1' then
                    ro(i).Cnt   <= (others => '0');
                    ro(i).Valid <= '0';
                end if;
            end if;
        end process;

    end generate;

    -- *** Reset Crossing ***
    i_rst_cc : entity work.osh_base_cc_reset_core
        generic map (
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            A_Clk    => In_Clk,
            A_RstIn  => In_RstIn,
            A_RstOut => InRstInt,
            B_Clk    => Out_Clk,
            B_RstIn  => Out_RstIn,
            B_RstOut => OutRstInt
        );

end architecture;
