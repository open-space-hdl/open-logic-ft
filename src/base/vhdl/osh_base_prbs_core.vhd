---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Rafael Basso, Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description:
---------------------------------------------------------------------------------------------------
-- A generic pseudo random binary sequence based on a linear-feedback shifter
-- register.
--
-- Documentation: doc/base/osh_base_prbs.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_prbs of Open Logic.
-- Wrappers:
--   osh_base_prbs                    plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_prbs_dtmr               ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_prbs_core is
    generic (
        Polynomial_g    : std_logic_vector;
        Seed_g          : std_logic_vector;
        BitsPerSymbol_g : positive   := 1;
        Tmr_g           : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Ports
        Clk           : in    std_logic;
        Rst           : in    tmr_sl_t(Tmr_g'range);
        -- Output
        Out_Data      : out   tmr_slv_t(Tmr_g'range)(BitsPerSymbol_g-1 downto 0);
        Out_Ready     : in    tmr_sl_t(Tmr_g'range)                                  := (others => '1');
        Out_Valid     : out   tmr_sl_t(Tmr_g'range);
        -- State
        State_Current : out   tmr_slv_t(Tmr_g'range)(Polynomial_g'length-1 downto 0);
        State_New     : in    tmr_slv_t(Tmr_g'range)(Polynomial_g'length-1 downto 0) := (others => (others => '0'));
        State_Set     : in    tmr_sl_t(Tmr_g'range)                                  := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_prbs_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c : string  := "osh_base_prbs";
    constant LfsrLenght_c : natural := max(BitsPerSymbol_g, Polynomial_g'length);

    -- Signals
    -- Two Process Method
    type TwoProcess_r is record
        Lfsr : std_logic_vector(LfsrLenght_c-1 downto 0);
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
            Lfsr => tmrVote(Regs(0).Lfsr, Regs(1).Lfsr, Regs(2).Lfsr)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Calculate LFSR Update Function
    function lfsrUpdate (
        lfsrReg : std_logic_vector(LfsrLenght_c-1 downto 0);
        bits    : positive) return std_logic_vector is
        -- Local Variables
        variable Lfsr_v       : std_logic_vector(LfsrLenght_c-1 downto 0) := lfsrReg;
        variable LfsrMasked_v : std_logic_vector(Polynomial_g'length-1 downto 0);
        variable NextBit_v    : std_logic;
    begin

        -- Update LFSR
        for bit in 0 to bits - 1 loop
            LfsrMasked_v := Lfsr_v(Polynomial_g'length-1 downto 0) and Polynomial_g;
            NextBit_v    := xor LfsrMasked_v;
            Lfsr_v       := Lfsr_v(Lfsr_v'high-1 downto 0) & NextBit_v;
        end loop;

        return Lfsr_v;
    end function;

    -- Generate LFSR Initial value
    function lfsrInitValue return std_logic_vector is
        variable Lfsr_v : std_logic_vector(LfsrLenght_c-1 downto 0) := (others => '0');
    begin
        Lfsr_v(Polynomial_g'length-1 downto 0) := Seed_g;

        -- Create any bits beyond Polynomial-length
        if LfsrLenght_c > Polynomial_g'length then
            Lfsr_v := lfsrUpdate(Lfsr_v, LfsrLenght_c - Polynomial_g'length);
        end if;

        return Lfsr_v;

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
        report "osh_base_prbs_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert Polynomial_g'length >= 2
        report errorMessage(EntityName_c, "Polynomial_g width must be at least 2")
        severity error;

    assert Seed_g'length = Polynomial_g'length
        report errorMessage(EntityName_c, "Seed_g width must match Polynomial_g width")
        severity error;

    assert fromUslv(Seed_g) /= 0
        report errorMessage(EntityName_c, "Seed_g MUST NOT be zero")
        severity error;

    assert BitsPerSymbol_g >= 1
        report errorMessage(EntityName_c, "BitsPerSymbol_g width must be larger or equal to 1")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        Out_Valid(copy)     <= '1';
        Out_Data(copy)      <= invertBitOrder(r_vote(copy).Lfsr(LfsrLenght_c-1 downto LfsrLenght_c-BitsPerSymbol_g));
        State_Current(copy) <= r_vote(copy).Lfsr(Polynomial_g'length-1 downto 0);

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            -- Normal Operation
            if Out_Ready(copy) = '1' then
                v.Lfsr := lfsrUpdate(c.Lfsr, BitsPerSymbol_g);
            end if;

            -- Set State
            if State_Set(copy) = '1' then
                v.Lfsr                                 := (others => '0');
                v.Lfsr(Polynomial_g'length-1 downto 0) := State_New(copy);
                if LfsrLenght_c > Polynomial_g'length then
                    v.Lfsr := lfsrUpdate(v.Lfsr, LfsrLenght_c - Polynomial_g'length);
                end if;
            end if;

            r_next(copy) <= v;
        end process;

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
                    r(i).Lfsr <= lfsrInitValue;
                end if;
            end if;
        end process;

    end generate;

end architecture;
