---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Systematic Reed-Solomon encoder over GF(2^m) for a stream of symbols, with symbol interleaving,
-- shortened blocks and an optional dual basis representation (e.g. CCSDS 131.0-B-5 section 4).
--
-- Documentation: doc/base/osh_base_rs_encode.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_rs_encode of Open Logic.
-- Wrappers:
--   osh_base_rs_encode               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_rs_encode_dtmr          ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_gf.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_rs_encode_core is
    generic (
        FieldPolynomial_g : std_logic_vector;
        CodewordSymbols_g : positive;
        DataSymbols_g     : positive;
        FirstRoot_g       : natural    := 0;
        RootStep_g        : positive   := 1;
        InterleaveDepth_g : positive   := 1;
        DualBasis_g       : natural    := 0;
        Tmr_g             : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Signals
        Clk        : in    std_logic;
        Rst        : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid   : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready   : out   tmr_sl_t(Tmr_g'range);
        In_Data    : in    tmr_slv_t(Tmr_g'range)(FieldPolynomial_g'length - 1 downto 0);
        In_Last    : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        -- Output
        Out_Valid  : out   tmr_sl_t(Tmr_g'range);
        Out_Ready  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(FieldPolynomial_g'length - 1 downto 0);
        Out_Parity : out   tmr_sl_t(Tmr_g'range);
        Out_Last   : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_rs_encode_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string                             := "osh_base_rs_encode";
    constant M_c          : positive                           := FieldPolynomial_g'length;
    constant Poly_c       : std_logic_vector(M_c - 1 downto 0) := FieldPolynomial_g;
    constant Roots_c      : natural                            := CodewordSymbols_g - DataSymbols_g;
    constant Depth_c      : positive                           := InterleaveDepth_g;
    constant MaxData_c    : positive                           := Depth_c * DataSymbols_g;
    constant Checks_c     : positive                           := Depth_c * Roots_c;
    constant Gen_c        : IntegerArray_t(0 to Roots_c)       := gfRsGenerator(Poly_c, Roots_c, FirstRoot_g, RootStep_g);

    -- Conversion matrices of the dual basis (identity for the polynomial basis)
    function basisMatrix (inverse : boolean) return IntegerArray_t is
        variable Identity_v : IntegerArray_t(0 to M_c - 1);
    begin
        if DualBasis_g = 0 then

            for i in 0 to M_c - 1 loop
                Identity_v(i) := 2**i;
            end loop;

            return Identity_v;
        elsif inverse then
            return gfDualBasisMatrixInv(Poly_c, DualBasis_g);
        else
            return gfDualBasisMatrix(Poly_c, DualBasis_g);
        end if;
    end function;

    constant ToDual_c   : IntegerArray_t(0 to M_c - 1) := basisMatrix(false);
    constant FromDual_c : IntegerArray_t(0 to M_c - 1) := basisMatrix(true);

    -- *** Types ***
    subtype Symbol_t is std_logic_vector(M_c - 1 downto 0);

    -- Remainder register of one codeword, index i holds the coefficient of x^i
    type Remainder_t is array (0 to Roots_c - 1) of Symbol_t;

    -- One remainder per codeword; entry 0 belongs to the codeword of the next symbol
    type Chain_t is array (0 to Depth_c - 1) of Remainder_t;

    type Fsm_t is (Flush_s, Data_s, Align_s, Parity_s);

    -- *** Two Process Record ***
    type TwoProcess_r is record
        Fsm       : Fsm_t;
        Chain     : Chain_t;
        Count     : natural range 0 to MaxData_c;
        Slot      : natural range 0 to Depth_c - 1;
        Steps     : natural range 0 to Checks_c;
        OutValid  : std_logic;
        OutData   : Symbol_t;
        OutParity : std_logic;
        OutLast   : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Fsm_t) return Fsm_t is
    begin
        return Fsm_t'val(tmrVote(Fsm_t'pos(a), Fsm_t'pos(b), Fsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : Remainder_t) return Remainder_t is
        variable Result_v : Remainder_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Chain_t) return Chain_t is
        variable Result_v : Chain_t;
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
            Fsm       => tmrVote(Regs(0).Fsm, Regs(1).Fsm, Regs(2).Fsm),
            Chain     => tmrVote(Regs(0).Chain, Regs(1).Chain, Regs(2).Chain),
            Count     => tmrVote(Regs(0).Count, Regs(1).Count, Regs(2).Count),
            Slot      => tmrVote(Regs(0).Slot, Regs(1).Slot, Regs(2).Slot),
            Steps     => tmrVote(Regs(0).Steps, Regs(1).Steps, Regs(2).Steps),
            OutValid  => tmrVote(Regs(0).OutValid, Regs(1).OutValid, Regs(2).OutValid),
            OutData   => tmrVote(Regs(0).OutData, Regs(1).OutData, Regs(2).OutData),
            OutParity => tmrVote(Regs(0).OutParity, Regs(1).OutParity, Regs(2).OutParity),
            OutLast   => tmrVote(Regs(0).OutLast, Regs(1).OutLast, Regs(2).OutLast)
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
        report "osh_base_rs_encode_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert M_c >= 3 and M_c <= 12
        report errorMessage(EntityName_c, "FieldPolynomial_g must have 3 to 12 bits")
        severity failure;

    assert gfIsPrimitive(Poly_c)
        report errorMessage(EntityName_c, "FieldPolynomial_g is not primitive")
        severity failure;

    assert CodewordSymbols_g <= 2**M_c - 1 and DataSymbols_g < CodewordSymbols_g
        report errorMessage(EntityName_c, "require DataSymbols_g < CodewordSymbols_g <= 2^m - 1")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v      : TwoProcess_r;
            variable OutFree_v : boolean;
            variable Head_v    : Remainder_t;
            variable Fb_v      : Symbol_t;
            variable Next_v    : natural range 0 to Depth_c;
        begin
            -- *** Keep two process variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Output handshake ***
            OutFree_v := (c.OutValid = '0') or (Out_Ready(copy) = '1');
            if Out_Ready(copy) = '1' then
                v.OutValid := '0';
            end if;

            -- *** Default: head of the chain unchanged ***
            Head_v         := c.Chain(0);
            In_Ready(copy) <= '0';

            case c.Fsm is

                -- Clear all remainders after reset
                when Flush_s =>
                    Head_v  := (others => (others => '0'));
                    v.Chain := c.Chain(1 to Depth_c - 1) & Head_v;
                    if c.Steps > 1 then
                        v.Steps := c.Steps - 1;
                    else
                        v.Fsm := Data_s;
                    end if;

                -- Pass the data and divide each codeword by g(x)
                when Data_s =>
                    if OutFree_v then
                        In_Ready(copy) <= '1';
                    end if;
                    if OutFree_v and In_Valid(copy) = '1' then
                        -- Remainder update of the codeword of this symbol
                        Fb_v := gfMatMult(FromDual_c, In_Data(copy)) xor c.Chain(0)(Roots_c - 1);

                        for i in Roots_c - 1 downto 1 loop
                            Head_v(i) := c.Chain(0)(i - 1) xor gfMult(Fb_v, std_logic_vector(to_unsigned(Gen_c(i), M_c)), Poly_c);
                        end loop;

                        Head_v(0) := gfMult(Fb_v, std_logic_vector(to_unsigned(Gen_c(0), M_c)), Poly_c);
                        v.Chain   := c.Chain(1 to Depth_c - 1) & Head_v;
                        -- Data output
                        v.OutValid  := '1';
                        v.OutData   := In_Data(copy);
                        v.OutParity := '0';
                        v.OutLast   := '0';
                        -- End of the block: bring the first codeword to the head of the chain (4.4.1 order)
                        v.Count := c.Count + 1;
                        Next_v  := c.Slot + 1;
                        if Next_v = Depth_c then
                            Next_v := 0;
                        end if;
                        v.Slot := Next_v;
                        if In_Last(copy) = '1' or c.Count = MaxData_c - 1 then
                            if Next_v = 0 then
                                v.Fsm   := Parity_s;
                                v.Steps := Checks_c;
                            else
                                v.Fsm   := Align_s;
                                v.Steps := Depth_c - Next_v;
                            end if;
                        end if;
                    end if;

                -- Rotate the chain without symbols (block length not a multiple of the interleaving depth)
                when Align_s =>
                    v.Chain := c.Chain(1 to Depth_c - 1) & Head_v;
                    if c.Steps > 1 then
                        v.Steps := c.Steps - 1;
                    else
                        v.Fsm   := Parity_s;
                        v.Steps := Checks_c;
                    end if;

                -- Output the check symbols: highest coefficient first, codewords in rotation
                when Parity_s =>
                    if OutFree_v then

                        for i in Roots_c - 1 downto 1 loop
                            Head_v(i) := c.Chain(0)(i - 1);
                        end loop;

                        Head_v(0)   := (others => '0');
                        v.Chain     := c.Chain(1 to Depth_c - 1) & Head_v;
                        v.OutValid  := '1';
                        v.OutData   := gfMatMult(ToDual_c, c.Chain(0)(Roots_c - 1));
                        v.OutParity := '1';
                        v.OutLast   := '0';
                        if c.Steps > 1 then
                            v.Steps := c.Steps - 1;
                        else
                            v.OutLast := '1';
                            v.Fsm     := Data_s;
                            v.Count   := 0;
                            v.Slot    := 0;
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
        Out_Valid(copy)  <= r_vote(copy).OutValid;
        Out_Data(copy)   <= r_vote(copy).OutData;
        Out_Parity(copy) <= r_vote(copy).OutParity;
        Out_Last(copy)   <= r_vote(copy).OutLast;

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
                    r(i).Fsm      <= Flush_s;
                    r(i).Steps    <= Depth_c;
                    r(i).Count    <= 0;
                    r(i).Slot     <= 0;
                    r(i).OutValid <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;
