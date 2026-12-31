---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Private entity of osh_base_rs_decode.
--
-- Syndromes S_i = r(beta^(j0+i)) of the I codewords of a block by Horner's rule, in two chains: one
-- receives a block while the key equation solver takes the other codeword by codeword.
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_private_rs_dec_syndrome of Open Logic.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_gf.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_private_rs_dec_syndrome_core is
    generic (
        FieldPolynomial_g : std_logic_vector;
        Roots_g           : positive;
        J0_g              : natural;
        RootStep_g        : positive;
        InterleaveDepth_g : positive;
        Tmr_g             : tmr_mode_t := TmrNone_c
    );
    port (
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Received symbols (polynomial basis), In_End with the last symbol of a block
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Valid  : in    tmr_sl_t(Tmr_g'range);
        In_Data   : in    tmr_slv_t(Tmr_g'range)(FieldPolynomial_g'length - 1 downto 0);
        In_End    : in    tmr_sl_t(Tmr_g'range);
        -- Syndromes of the next codeword of the oldest complete block (S_0 in the low bits)
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(Roots_g * FieldPolynomial_g'length - 1 downto 0);
        Out_Next  : in    tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_private_rs_dec_syndrome_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant M_c     : positive                           := FieldPolynomial_g'length;
    constant Poly_c  : std_logic_vector(M_c - 1 downto 0) := FieldPolynomial_g;
    constant Order_c : positive                           := 2**M_c - 1;
    constant Depth_c : positive                           := InterleaveDepth_g;

    -- *** Types ***
    subtype Syndromes_t is std_logic_vector(Roots_g * M_c - 1 downto 0);

    type Chain_t is array (0 to Depth_c - 1) of Syndromes_t;

    type Chains_t is array (0 to 1) of Chain_t;

    type Fsm_t is (Flush_s, Run_s);

    -- Roots beta^(j0+i) = alpha^(gamma (j0+i)) of the syndromes
    function syndromeRoots return IntegerArray_t is
        variable R_v : IntegerArray_t(0 to Roots_g - 1);
    begin

        for i in 0 to Roots_g - 1 loop
            R_v(i) := gfAlphaPowInt((RootStep_g mod Order_c) * ((J0_g + i) mod Order_c), Poly_c);
        end loop;

        return R_v;
    end function;

    constant Root_c : IntegerArray_t(0 to Roots_g - 1) := syndromeRoots;

    -- *** Two Process Record ***
    type TwoProcess_r is record
        Fsm    : Fsm_t;
        Chains : Chains_t;
        Act    : natural range 0 to 1;
        Cons   : natural range 0 to 1;
        Pend   : std_logic_vector(0 to 1);
        Taken  : natural range 0 to Depth_c - 1;
        Steps  : natural range 0 to Depth_c;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Fsm_t) return Fsm_t is
    begin
        return Fsm_t'val(tmrVote(Fsm_t'pos(a), Fsm_t'pos(b), Fsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : Chain_t) return Chain_t is
        variable Result_v : Chain_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Chains_t) return Chains_t is
        variable Result_v : Chains_t;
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
            Fsm    => tmrVote(Regs(0).Fsm, Regs(1).Fsm, Regs(2).Fsm),
            Chains => tmrVote(Regs(0).Chains, Regs(1).Chains, Regs(2).Chains),
            Act    => tmrVote(Regs(0).Act, Regs(1).Act, Regs(2).Act),
            Cons   => tmrVote(Regs(0).Cons, Regs(1).Cons, Regs(2).Cons),
            Pend   => tmrVote(Regs(0).Pend, Regs(1).Pend, Regs(2).Pend),
            Taken  => tmrVote(Regs(0).Taken, Regs(1).Taken, Regs(2).Taken),
            Steps  => tmrVote(Regs(0).Steps, Regs(1).Steps, Regs(2).Steps)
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
        report "osh_base_private_rs_dec_syndrome_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v   : TwoProcess_r;
            variable Head_v : Syndromes_t;
            variable S_v    : std_logic_vector(M_c - 1 downto 0);
        begin
            -- *** Keep two process variables stable ***
            c := r_vote(copy);
            v := c;

            case c.Fsm is

                -- Clear both chains after reset
                when Flush_s =>

                    for ch in 0 to 1 loop
                        v.Chains(ch) := c.Chains(ch)(1 to Depth_c - 1) & Syndromes_t'(others => '0');
                    end loop;

                    if c.Steps > 1 then
                        v.Steps := c.Steps - 1;
                    else
                        v.Fsm := Run_s;
                    end if;

                when Run_s =>
                    -- Horner step S_i := S_i * beta^(j0+i) + r for the codeword of the received symbol
                    if In_Valid(copy) = '1' then

                        for i in 0 to Roots_g - 1 loop
                            S_v                                      := c.Chains(c.Act)(0)((i + 1) * M_c - 1 downto i * M_c);
                            S_v                                      := gfMult(S_v, std_logic_vector(to_unsigned(Root_c(i), M_c)), Poly_c);
                            Head_v((i + 1) * M_c - 1 downto i * M_c) := S_v xor In_Data(copy);
                        end loop;

                        v.Chains(c.Act) := c.Chains(c.Act)(1 to Depth_c - 1) & Head_v;
                        if In_End(copy) = '1' then
                            v.Pend(c.Act) := '1';
                            v.Act         := 1 - c.Act;
                        end if;
                    end if;
                    -- The key equation solver takes a codeword: clear it and move on. After the last codeword the
                    -- chain is all zero, whatever the length of the block was, and receives the block after next.
                    if c.Pend(c.Cons) = '1' and Out_Next(copy) = '1' then
                        v.Chains(c.Cons) := c.Chains(c.Cons)(1 to Depth_c - 1) & Syndromes_t'(others => '0');
                        if c.Taken = Depth_c - 1 then
                            v.Pend(c.Cons) := '0';
                            v.Cons         := 1 - c.Cons;
                            v.Taken        := 0;
                        else
                            v.Taken := c.Taken + 1;
                        end if;
                    end if;

                -- coverage off
                when others => v.Fsm := Flush_s; -- unreachable code, safe recovery
                -- coverage on

            end case;

            -- *** Assign to signal ***
            r_next(copy) <= v;

        end process;

        -- *** Outputs ***
        In_Ready(copy)  <= '1' when r_vote(copy).Fsm = Run_s and r_vote(copy).Pend(r_vote(copy).Act) = '0' else '0';
        Out_Valid(copy) <= '1' when r_vote(copy).Fsm = Run_s and r_vote(copy).Pend(r_vote(copy).Cons) = '1' else '0';
        Out_Data(copy)  <= r_vote(copy).Chains(r_vote(copy).Cons)(0);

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
                    r(i).Fsm   <= Flush_s;
                    r(i).Steps <= Depth_c;
                    r(i).Act   <= 0;
                    r(i).Cons  <= 0;
                    r(i).Pend  <= "00";
                    r(i).Taken <= 0;
                end if;
            end if;
        end process;

    end generate;

end architecture;
