---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a sample and hold. The output holds the last
-- sampled value until a new sample is taken.
--
-- Documentation: doc/base/osh_base_sample_hold.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_sample_hold of Open Logic.
-- Wrappers:
--   osh_base_sample_hold             plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_sample_hold_dtmr        ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_sample_hold_core is
    generic (
        Width_g      : positive;
        ResetValue_g : std_logic_vector;
        ResetValid_g : boolean    := true;
        Tmr_g        : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Data   : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Valid  : in    tmr_sl_t(Tmr_g'range);
        -- Output
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Valid : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_sample_hold_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Reset value as std_logic_vector
    constant EntityName_c : string                                 := "osh_base_sample_hold";
    constant RstVal_c     : std_logic_vector(Width_g - 1 downto 0) := ResetValue_g;
    constant RstValid_c   : std_logic                              := choose(ResetValid_g, '1', '0');

    -- Two Process Method
    type TwoProcess_r is record
        Data  : std_logic_vector(Width_g - 1 downto 0);
        Valid : std_logic;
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
            Data  => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
            Valid => tmrVote(Regs(0).Valid, Regs(1).Valid, Regs(2).Valid)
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
        report "osh_base_sample_hold_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- Assertions
    -- synthesis translate_off
    assert ResetValue_g'length = Width_g
        report errorMessage(EntityName_c, "ResetValue_g must have the same length as Width_g")
        severity failure;
    -- synthesis translate_on

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- Sample and hold process
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            if In_Valid(copy) = '1' then
                v.Data  := In_Data(copy);
                v.Valid := '1';
            end if;

            r_next(copy) <= v;
        end process;

        Out_Data(copy)  <= r_vote(copy).Data;
        Out_Valid(copy) <= r_vote(copy).Valid;

    end generate;

    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).Data  <= RstVal_c;
                    r(i).Valid <= RstValid_c;
                end if;
            end if;
        end process;

    end generate;

end architecture;
