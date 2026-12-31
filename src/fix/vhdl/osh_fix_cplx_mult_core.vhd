---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a complex multiplication in different architectures.
--
-- Documentation: doc/fix/osh_fix_cplx_mult.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_cplx_mult of Open Logic.
-- Wrappers:
--   osh_fix_cplx_mult                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_cplx_mult_dtmr           ports with suffix _0/_1/_2, distributed TMR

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
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_cplx_mult_core is
    generic (
        -- Functionality
        Mode_g           : string     := "MULT";
        Implementation_g : string     := "MULT3";
        IqHandling_g     : string     := "Parallel";
        AFmt_g           : string;
        BFmt_g           : string;
        ResultFmt_g      : string;
        Round_g          : string     := FixRound_Trunc_c;
        Saturate_g       : string     := FixSaturate_Warn_c;
        MultRegs_g       : natural    := 1;
        Tmr_g            : tmr_mode_t := TmrNone_c
    -- Formats / Round / Saturate
    -- Registers
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        InA_I     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(AFmt_g) - 1 downto 0);
        InA_Q     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(AFmt_g) - 1 downto 0);
        InA_IQ    : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(AFmt_g) - 1 downto 0);
        InB_I     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(BFmt_g) - 1 downto 0);
        InB_Q     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(BFmt_g) - 1 downto 0);
        InB_IQ    : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(BFmt_g) - 1 downto 0);
        In_Last   : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        -- Output
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_I     : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(ResultFmt_g) - 1 downto 0);
        Out_Q     : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(ResultFmt_g) - 1 downto 0);
        Out_IQ    : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(ResultFmt_g) - 1 downto 0);
        Out_Last  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_cplx_mult_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant EntityName_c : string := "osh_fix_cplx_mult";

    -- *** Two Process Method ***
    type TwoProcess_r is record
        IsQ : std_logic;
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
            IsQ => tmrVote(Regs(0).IsQ, Regs(1).IsQ, Regs(2).IsQ)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    signal IsQ : tmr_sl_t(Tmr_g'range);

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
        report "osh_fix_cplx_mult_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert compareNoCase(Mode_g, "MULT") or compareNoCase(Mode_g, "MIX")
        report errorMessage(EntityName_c, "Invalid Mode_g: " & Mode_g)
        severity error;

    assert compareNoCase(IqHandling_g, "Parallel") or compareNoCase(IqHandling_g, "TDM")
        report errorMessage(EntityName_c, "Invalid IqHandling_g: " & IqHandling_g)
        severity error;

    assert compareNoCase(Implementation_g, "MULT4") or compareNoCase(Implementation_g, "MULT3")
        report errorMessage(EntityName_c, "Invalid Implementation_g: " & Implementation_g)
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** I/Q detection (TDM only) ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            if In_Valid(copy) = '1' then
                -- Resynchronize with last
                if In_Last(copy) = '1' then
                    v.IsQ := '0';
                -- Toggle otherwise
                else
                    v.IsQ := not c.IsQ;
                end if;
            end if;

            r_next(copy) <= v;
        end process;

        IsQ(copy) <= r_vote(copy).IsQ;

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
                    r(i).IsQ <= '0';
                end if;
            end if;
        end process;

    end generate;

    -- *** Arithmetic ***
    i_pipe : entity work.osh_fix_private_cplx_mult_core
        generic map (
            Mode_g           => Mode_g,
            Implementation_g => Implementation_g,
            IqHandling_g     => IqHandling_g,
            AFmt_g           => AFmt_g,
            BFmt_g           => BFmt_g,
            ResultFmt_g      => ResultFmt_g,
            Round_g          => Round_g,
            Saturate_g       => Saturate_g,
            MultRegs_g       => MultRegs_g,
            Tmr_g            => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Valid  => In_Valid,
            InA_I     => InA_I,
            InA_Q     => InA_Q,
            InA_IQ    => InA_IQ,
            InB_I     => InB_I,
            InB_Q     => InB_Q,
            InB_IQ    => InB_IQ,
            In_Last   => In_Last,
            In_IsQ    => IsQ,
            Out_Valid => Out_Valid,
            Out_I     => Out_I,
            Out_Q     => Out_Q,
            Out_IQ    => Out_IQ,
            Out_Last  => Out_Last
        );

end architecture;
