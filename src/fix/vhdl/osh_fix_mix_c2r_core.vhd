---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a complex-to-real mixer.
--
-- Documentation: doc/fix/osh_fix_mix_c2r.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_mix_c2r of Open Logic.
-- Wrappers:
--   osh_fix_mix_c2r                  plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_mix_c2r_dtmr             ports with suffix _0/_1/_2, distributed TMR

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
entity osh_fix_mix_c2r_core is
    generic (
        -- Formats / Round / Saturate
        InFmt_g      : string;
        MixFmt_g     : string;
        OutFmt_g     : string;
        Round_g      : string     := FixRound_Trunc_c;
        Saturate_g   : string     := FixSaturate_Warn_c;
        MultRegs_g   : natural    := 1;
        IqHandling_g : string     := "Parallel";
        Tmr_g        : tmr_mode_t := TmrNone_c
    -- Registers
    -- I/Q Handling
    );
    port (
        -- Control Ports
        Clk         : in    std_logic;
        Rst         : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid    : in    tmr_sl_t(Tmr_g'range)                                                := (others => '1');
        In_SigI     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0)  := (others => (others => '0'));
        In_SigQ     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0)  := (others => (others => '0'));
        In_MixI     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(MixFmt_g) - 1 downto 0) := (others => (others => '0'));
        In_MixQ     : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(MixFmt_g) - 1 downto 0) := (others => (others => '0'));
        In_SigIQ    : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InFmt_g) - 1 downto 0)  := (others => (others => '0'));
        In_MixIQ    : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(MixFmt_g) - 1 downto 0) := (others => (others => '0'));
        In_Last     : in    tmr_sl_t(Tmr_g'range)                                                := (others => '0');
        -- Output
        Out_Valid   : out   tmr_sl_t(Tmr_g'range);
        Out_SigReal : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_mix_c2r_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant EntityName_c : string := "osh_fix_mix_c2r";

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
        report "osh_fix_mix_c2r_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert compareNoCase(IqHandling_g, "Parallel") or compareNoCase(IqHandling_g, "TDM")
        report errorMessage(EntityName_c, "Invalid IqHandling_g: " & IqHandling_g)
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
    i_pipe : entity work.osh_fix_private_mix_c2r_core
        generic map (
            InFmt_g      => InFmt_g,
            MixFmt_g     => MixFmt_g,
            OutFmt_g     => OutFmt_g,
            Round_g      => Round_g,
            Saturate_g   => Saturate_g,
            MultRegs_g   => MultRegs_g,
            IqHandling_g => IqHandling_g,
            Tmr_g        => Tmr_g
        )
        port map (
            Clk         => Clk,
            Rst         => Rst,
            In_Valid    => In_Valid,
            In_SigI     => In_SigI,
            In_SigQ     => In_SigQ,
            In_MixI     => In_MixI,
            In_MixQ     => In_MixQ,
            In_SigIQ    => In_SigIQ,
            In_MixIQ    => In_MixIQ,
            In_IsQ      => IsQ,
            Out_Valid   => Out_Valid,
            Out_SigReal => Out_SigReal
        );

end architecture;
