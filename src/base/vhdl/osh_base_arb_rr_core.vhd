---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements an efficient round-robin arbiter.
--
-- Documentation: doc/base/osh_base_arb_rr.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_arb_rr of Open Logic.
-- Wrappers:
--   osh_base_arb_rr                  plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_arb_rr_dtmr             ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_arb_rr_core is
    generic (
        Width_g : positive;
        Tmr_g   : tmr_mode_t := TmrNone_c
    );
    port (
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        In_Req    : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        Out_Grant : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        Out_Ready : in    tmr_sl_t(Tmr_g'range);
        Out_Valid : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_arb_rr_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Two Process Method
    type TwoProcess_r is record
        Mask : std_logic_vector(Width_g-1 downto 0);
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
            Mask => tmrVote(Regs(0).Mask, Regs(1).Mask, Regs(2).Mask)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Component connection signals
    signal RequestMasked : tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
    signal GrantMasked   : tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
    signal GrantUnmasked : tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);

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
        report "osh_base_arb_rr_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

    end generate;

    -- Only generate code for non-zero sized arbiters to avoid illegal range delcarations
    g_non_zero : if Width_g > 0 generate

        g_copy : for copy in Tmr_g'range generate

            -- *** Combinatorial Process ***
            p_comb : process (all) is
                variable c, v    : TwoProcess_r;
                variable Grant_v : std_logic_vector(Width_g-1 downto 0);
            begin
                -- hold variables stable
                c := r_vote(copy);
                v := c;

                -- Round Robing Logic
                RequestMasked(copy) <= In_Req(copy) and c.Mask;

                -- Generate Grant
                if unsigned(GrantMasked(copy)) = 0 then
                    Grant_v := GrantUnmasked(copy);
                else
                    Grant_v := GrantMasked(copy);
                end if;

                -- Update mask
                if (unsigned(Grant_v) /= 0) and (Out_Ready(copy) = '1') then
                    v.Mask := '0' & ppcOr(Grant_v(Grant_v'high downto 1));
                end if;

                -- *** Outputs ***
                if unsigned(Grant_v) /= 0 then
                    Out_Valid(copy) <= '1';
                else
                    Out_Valid(copy) <= '0';
                end if;

                Out_Grant(copy) <= Grant_v;

                -- Apply to record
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
                        r(i).Mask <= (others => '0');
                    end if;
                end if;
            end process;

        end generate;

        -- *** Component Instantiations ***
        i_prio_masked : entity work.osh_base_arb_prio_core
            generic map (
                Width_g   => Width_g,
                Latency_g => 0,
                Tmr_g     => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Req    => RequestMasked,
                Out_Grant => GrantMasked
            );

        i_prio_unmasked : entity work.osh_base_arb_prio_core
            generic map (
                Width_g   => Width_g,
                Latency_g => 0,
                Tmr_g     => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Req    => In_Req,
                Out_Grant => GrantUnmasked
            );

    end generate;

end architecture;
