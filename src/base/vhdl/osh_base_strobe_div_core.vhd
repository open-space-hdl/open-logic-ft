---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Benoit Stef, Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic strobe divider. It forwards only every Nth single
-- cycle pulse to the output.
--
-- Documentation: doc/base/osh_base_strobe_div.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_strobe_div of Open Logic.
-- Wrappers:
--   osh_base_strobe_div              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_strobe_div_dtmr         ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_strobe_div_core is
    generic (
        MaxRatio_g   : positive;
        Latency_g    : natural range 0 to 1 := 1;
        AsyncReset_g : boolean              := false;
        ResetAll_g   : boolean              := false;
        Tmr_g        : tmr_mode_t           := TmrNone_c
    );
    port (
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        In_Ratio  : in    tmr_slv_t(Tmr_g'range)(log2ceil(MaxRatio_g)-1 downto 0) := (others => toUslv(MaxRatio_g-1, log2ceil(MaxRatio_g)));
        In_Valid  : in    tmr_sl_t(Tmr_g'range);
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Ready : in    tmr_sl_t(Tmr_g'range)                                   := (others => '1')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_strobe_div_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        Count    : natural range 0 to MaxRatio_g-1;
        OutValid : std_logic;
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        Count    => 0,
        OutValid => '0'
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
            Count    => tmrVote(Regs(0).Count, Regs(1).Count, Regs(2).Count),
            OutValid => tmrVote(Regs(0).OutValid, Regs(1).OutValid, Regs(2).OutValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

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
        report "osh_base_strobe_div_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

        p_comb : process (all) is
            variable OutValid_v : std_logic;
            variable c, v       : TwoProcess_r;
        begin
            -- *** hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- Ratio Counter
            if In_Valid(copy) = '1' then
                if c.Count >= unsigned(In_Ratio(copy)) or MaxRatio_g = 1 then
                    v.Count    := 0;
                    v.OutValid := '1';
                else
                    v.Count := c.Count + 1;
                end if;
            end if;

            -- Latency Handling
            if Latency_g = 0 then
                OutValid_v := v.OutValid;
            else
                OutValid_v := c.OutValid;
            end if;

            -- Generate output Latency 1
            if OutValid_v = '1' and Out_Ready(copy) = '1' then
                v.OutValid := '0';
            end if;

            -- Outputs
            Out_Valid(copy) <= OutValid_v;

            -- *** assign signal ***
            r_next(copy) <= v;
        end process;

    end generate;

    -- *** Sequential Process ***
    -- Every register is reset, so ResetAll_g has no effect.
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
                    r(i) <= TwoProcessRst_c;
                end if;
            end if;
        end process;

    end generate;

end architecture;
