---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements an efficient priority arbiter. The highest index of
-- the input has priority.
--
-- Documentation: doc/base/osh_base_arb_prio.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_arb_prio of Open Logic.
-- Wrappers:
--   osh_base_arb_prio                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_arb_prio_dtmr           ports with suffix _0/_1/_2, distributed TMR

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
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_arb_prio_core is
    generic (
        Width_g      : positive;
        Latency_g    : natural    := 1;
        AsyncReset_g : boolean    := false;
        ResetAll_g   : boolean    := false;
        Tmr_g        : tmr_mode_t := TmrNone_c
    );
    port (
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        In_Req    : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        Out_Grant : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_arb_prio_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    signal Grant : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_arb_prio_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        -- *** Combinatorial Process ***
        p_grant : process (all) is
            variable OredRequest_v : std_logic_vector(Width_g - 1 downto 0);
        begin
            -- Or request vector
            OredRequest_v := ppcOr(In_Req(copy));

            -- Calculate Grant with Edge Detection
            Grant(copy) <= OredRequest_v and not ('0' & OredRequest_v(OredRequest_v'high downto 1));
        end process;

        g_no_latency : if Latency_g = 0 generate
            Out_Grant(copy) <= Grant(copy);
        end generate;

    end generate;

    -- *** Output Registers ***
    g_latency : if Latency_g > 0 generate
        type Pipe_t is array (1 to Latency_g) of std_logic_vector(Width_g - 1 downto 0);

        type TwoProcess_r is record
            Grant : Pipe_t;
        end record;

        constant TwoProcessRst_c : TwoProcess_r := (Grant => (others => (others => '0')));

        type TwoProcess_t is array (natural range <>) of TwoProcess_r;

        function tmrVote (a, b, c : Pipe_t) return Pipe_t is
            variable Result_v : Pipe_t;
        begin

            for i in a'range loop
                Result_v(i) := tmrVote(a(i), b(i), c(i));
            end loop;

            return Result_v;
        end function;

        function vote (
            Regs   : TwoProcess_t;
            Bypass : std_logic) return TwoProcess_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                Grant => tmrVote(Regs(0).Grant, Regs(1).Grant, Regs(2).Grant)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1);
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            p_comb : process (all) is
                variable c, v : TwoProcess_r;
            begin
                c := r_vote(copy);
                v := c;

                v.Grant(1) := Grant(copy);

                for i in 2 to Latency_g loop
                    v.Grant(i) := c.Grant(i - 1);
                end loop;

                r_next(copy) <= v;
            end process;

            Out_Grant(copy) <= r_vote(copy).Grant(Latency_g);

        end generate;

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

    end generate;

end architecture;
