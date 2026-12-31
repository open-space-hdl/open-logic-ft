---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Private entity of osh_base_rs_decode.
--
-- Scales the syndromes of each codeword to its transmitted length (S'_i = S_i f^(j0+i)) and solves the
-- key equation with the reformulated inversionless Berlekamp-Massey algorithm (RiBM, one iteration per
-- clock cycle, 2t iterations per codeword).
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_private_rs_dec_kes of Open Logic.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_gf.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_private_rs_dec_kes_core is
    generic (
        FieldPolynomial_g : std_logic_vector;
        T_g               : positive;
        InterleaveDepth_g : positive;
        Tmr_g             : tmr_mode_t := TmrNone_c
    );
    port (
        Clk         : in    std_logic;
        Rst         : in    tmr_sl_t(Tmr_g'range);
        -- Syndromes of the codewords of the block
        Syn_Valid   : in    tmr_sl_t(Tmr_g'range);
        Syn_Data    : in    tmr_slv_t(Tmr_g'range)(2 * T_g * FieldPolynomial_g'length - 1 downto 0);
        Syn_Next    : out   tmr_sl_t(Tmr_g'range);
        -- Block
        Blk_Valid   : in    tmr_sl_t(Tmr_g'range);
        Blk_Good    : in    tmr_sl_t(Tmr_g'range);
        Blk_Scale   : in    tmr_slv_t(Tmr_g'range)(FieldPolynomial_g'length - 1 downto 0);
        Blk_ScaleJ0 : in    tmr_slv_t(Tmr_g'range)(FieldPolynomial_g'length - 1 downto 0);
        Blk_Done    : out   tmr_sl_t(Tmr_g'range);
        -- Results, one per codeword
        Stg_Free    : in    tmr_sl_t(Tmr_g'range);
        Stg_Write   : out   tmr_sl_t(Tmr_g'range);
        Stg_Index   : out   tmr_slv_t(Tmr_g'range)(max(log2ceil(InterleaveDepth_g), 1) - 1 downto 0);
        Stg_Lambda  : out   tmr_slv_t(Tmr_g'range)((T_g + 1) * FieldPolynomial_g'length - 1 downto 0);
        Stg_Omega   : out   tmr_slv_t(Tmr_g'range)(T_g * FieldPolynomial_g'length - 1 downto 0);
        Stg_Deg     : out   tmr_slv_t(Tmr_g'range)(log2ceil(T_g + 1) - 1 downto 0);
        Stg_Fail    : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_private_rs_dec_kes_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant M_c     : positive                           := FieldPolynomial_g'length;
    constant Poly_c  : std_logic_vector(M_c - 1 downto 0) := FieldPolynomial_g;
    constant Depth_c : positive                           := InterleaveDepth_g;
    constant One_c   : std_logic_vector(M_c - 1 downto 0) := std_logic_vector(to_unsigned(1, M_c));

    -- *** Types ***
    subtype Symbol_t is std_logic_vector(M_c - 1 downto 0);

    type Syndromes_t is array (0 to 2 * T_g - 1) of Symbol_t;

    type Pe_t is array (0 to 3 * T_g + 1) of Symbol_t;

    type BlkFsm_t is (Idle_s, Scale_s, Skip_s, Wait_s);

    type RiFsm_t is (Idle_s, Run_s, Out_s);

    -- *** Two Process Record ***
    type TwoProcess_r is record
        BlkFsm : BlkFsm_t;
        ScCw   : natural range 0 to Depth_c - 1;
        ScIdx  : natural range 0 to 2 * T_g - 1;
        ScFac  : Symbol_t;
        Buf    : Syndromes_t;
        BufOk  : std_logic;
        BufCw  : natural range 0 to Depth_c - 1;
        Skip   : natural range 0 to Depth_c;
        RiFsm  : RiFsm_t;
        Delta  : Pe_t;
        Theta  : Pe_t;
        Gam    : Symbol_t;
        K      : integer range -(2 * T_g + 2) to 2 * T_g + 2;
        Iter   : natural range 0 to 2 * T_g;
        RiCw   : natural range 0 to Depth_c - 1;
        SynNxt : std_logic;
        Done   : std_logic;
        StgWr  : std_logic;
        StgIdx : natural range 0 to Depth_c - 1;
        StgL   : std_logic_vector((T_g + 1) * M_c - 1 downto 0);
        StgO   : std_logic_vector(T_g * M_c - 1 downto 0);
        StgDeg : natural range 0 to T_g;
        StgF   : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : BlkFsm_t) return BlkFsm_t is
    begin
        return BlkFsm_t'val(tmrVote(BlkFsm_t'pos(a), BlkFsm_t'pos(b), BlkFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : Syndromes_t) return Syndromes_t is
        variable Result_v : Syndromes_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : RiFsm_t) return RiFsm_t is
    begin
        return RiFsm_t'val(tmrVote(RiFsm_t'pos(a), RiFsm_t'pos(b), RiFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : Pe_t) return Pe_t is
        variable Result_v : Pe_t;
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
            BlkFsm => tmrVote(Regs(0).BlkFsm, Regs(1).BlkFsm, Regs(2).BlkFsm),
            ScCw   => tmrVote(Regs(0).ScCw, Regs(1).ScCw, Regs(2).ScCw),
            ScIdx  => tmrVote(Regs(0).ScIdx, Regs(1).ScIdx, Regs(2).ScIdx),
            ScFac  => tmrVote(Regs(0).ScFac, Regs(1).ScFac, Regs(2).ScFac),
            Buf    => tmrVote(Regs(0).Buf, Regs(1).Buf, Regs(2).Buf),
            BufOk  => tmrVote(Regs(0).BufOk, Regs(1).BufOk, Regs(2).BufOk),
            BufCw  => tmrVote(Regs(0).BufCw, Regs(1).BufCw, Regs(2).BufCw),
            Skip   => tmrVote(Regs(0).Skip, Regs(1).Skip, Regs(2).Skip),
            RiFsm  => tmrVote(Regs(0).RiFsm, Regs(1).RiFsm, Regs(2).RiFsm),
            Delta  => tmrVote(Regs(0).Delta, Regs(1).Delta, Regs(2).Delta),
            Theta  => tmrVote(Regs(0).Theta, Regs(1).Theta, Regs(2).Theta),
            Gam    => tmrVote(Regs(0).Gam, Regs(1).Gam, Regs(2).Gam),
            K      => tmrVote(Regs(0).K, Regs(1).K, Regs(2).K),
            Iter   => tmrVote(Regs(0).Iter, Regs(1).Iter, Regs(2).Iter),
            RiCw   => tmrVote(Regs(0).RiCw, Regs(1).RiCw, Regs(2).RiCw),
            SynNxt => tmrVote(Regs(0).SynNxt, Regs(1).SynNxt, Regs(2).SynNxt),
            Done   => tmrVote(Regs(0).Done, Regs(1).Done, Regs(2).Done),
            StgWr  => tmrVote(Regs(0).StgWr, Regs(1).StgWr, Regs(2).StgWr),
            StgIdx => tmrVote(Regs(0).StgIdx, Regs(1).StgIdx, Regs(2).StgIdx),
            StgL   => tmrVote(Regs(0).StgL, Regs(1).StgL, Regs(2).StgL),
            StgO   => tmrVote(Regs(0).StgO, Regs(1).StgO, Regs(2).StgO),
            StgDeg => tmrVote(Regs(0).StgDeg, Regs(1).StgDeg, Regs(2).StgDeg),
            StgF   => tmrVote(Regs(0).StgF, Regs(1).StgF, Regs(2).StgF)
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
        report "osh_base_private_rs_dec_kes_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
            variable c, v  : TwoProcess_r;
            variable D0_v  : Symbol_t;
            variable Deg_v : natural range 0 to T_g;
            variable Len_v : integer range -(2 * T_g + 2) to 2 * T_g + 2;
            variable Syn_v : Syndromes_t;
        begin
            -- *** Keep two process variables stable ***
            c := r_vote(copy);
            v := c;

            v.SynNxt := '0';
            v.Done   := '0';
            v.StgWr  := '0';

            -- *** Block sequencer and syndrome scaling ***
            case c.BlkFsm is

                when Idle_s =>
                    if Blk_Valid(copy) = '1' and Syn_Valid(copy) = '1' and c.Done = '0' then
                        if Blk_Good(copy) = '0' then
                            v.BlkFsm := Skip_s;
                            v.Skip   := 0;
                        elsif Stg_Free(copy) = '1' then
                            v.BlkFsm := Scale_s;
                            v.ScCw   := 0;
                            v.ScIdx  := 0;
                            v.ScFac  := Blk_ScaleJ0(copy);
                        end if;
                    end if;

                -- S'_i = S_i * f^(j0+i), one syndrome per cycle
                when Scale_s =>
                    if c.BufOk = '0' and c.SynNxt = '0' and Syn_Valid(copy) = '1' then

                        for i in 0 to 2 * T_g - 1 loop
                            Syn_v(i) := Syn_Data(copy)((i + 1) * M_c - 1 downto i * M_c);
                        end loop;

                        v.Buf(c.ScIdx) := gfMult(Syn_v(c.ScIdx), c.ScFac, Poly_c);
                        v.ScFac        := gfMult(c.ScFac, Blk_Scale(copy), Poly_c);
                        if c.ScIdx = 2 * T_g - 1 then
                            v.ScIdx  := 0;
                            v.ScFac  := Blk_ScaleJ0(copy);
                            v.BufOk  := '1';
                            v.BufCw  := c.ScCw;
                            v.SynNxt := '1';
                            if c.ScCw = Depth_c - 1 then
                                v.BlkFsm := Wait_s;
                            else
                                v.ScCw := c.ScCw + 1;
                            end if;
                        else
                            v.ScIdx := c.ScIdx + 1;
                        end if;
                    end if;

                -- Block without decoding: take the syndromes of all codewords
                when Skip_s =>
                    if c.Skip = Depth_c then
                        v.Done   := '1';
                        v.BlkFsm := Idle_s;
                    elsif c.SynNxt = '0' and Syn_Valid(copy) = '1' then
                        v.SynNxt := '1';
                        v.Skip   := c.Skip + 1;
                    end if;

                -- Wait until the last codeword is solved
                when Wait_s =>
                    if c.RiFsm = Out_s and c.RiCw = Depth_c - 1 then
                        v.Done   := '1';
                        v.BlkFsm := Idle_s;
                    end if;

                -- coverage off
                when others => v.BlkFsm := Idle_s; -- unreachable code, safe recovery
                -- coverage on

            end case;

            -- *** RiBM ***
            case c.RiFsm is

                when Idle_s =>
                    if c.BufOk = '1' then

                        for i in 0 to 3 * T_g + 1 loop
                            if i < 2 * T_g then
                                v.Delta(i) := c.Buf(i);
                            elsif i = 3 * T_g then
                                v.Delta(i) := One_c;
                            else
                                v.Delta(i) := (others => '0');
                            end if;
                        end loop;

                        v.Theta := v.Delta;
                        v.Gam   := One_c;
                        v.K     := 0;
                        v.Iter  := 0;
                        v.RiCw  := c.BufCw;
                        v.BufOk := '0';
                        v.RiFsm := Run_s;
                    end if;

                when Run_s =>
                    D0_v := c.Delta(0);

                    for i in 0 to 3 * T_g loop
                        v.Delta(i) := gfMult(c.Gam, c.Delta(i + 1), Poly_c) xor gfMult(D0_v, c.Theta(i), Poly_c);
                    end loop;

                    v.Delta(3 * T_g + 1) := (others => '0');
                    if unsigned(D0_v) /= 0 and c.K >= 0 then

                        for i in 0 to 3 * T_g loop
                            v.Theta(i) := c.Delta(i + 1);
                        end loop;

                        v.Theta(3 * T_g + 1) := (others => '0');
                        v.Gam                := D0_v;
                        v.K                  := -c.K - 1;
                    else
                        v.K := c.K + 1;
                    end if;
                    if c.Iter = 2 * T_g - 1 then
                        v.RiFsm := Out_s;
                    else
                        v.Iter := c.Iter + 1;
                    end if;

                -- Locator lambda_i = delta_(t+i), evaluator omega_i = delta_i, register length L = t - k/2
                when Out_s =>
                    Deg_v := 0;

                    for i in 0 to T_g loop
                        v.StgL((i + 1) * M_c - 1 downto i * M_c) := c.Delta(T_g + i);
                        if unsigned(c.Delta(T_g + i)) /= 0 then
                            Deg_v := i;
                        end if;
                    end loop;

                    for i in 0 to T_g - 1 loop
                        v.StgO((i + 1) * M_c - 1 downto i * M_c) := c.Delta(i);
                    end loop;

                    v.StgDeg := Deg_v;
                    v.StgF   := '0';
                    if c.K < 0 then
                        v.StgF := '1';
                    else
                        Len_v := T_g - c.K / 2;
                        if Len_v /= Deg_v then
                            v.StgF := '1';
                        end if;
                    end if;
                    v.StgWr  := '1';
                    v.StgIdx := c.RiCw;
                    v.RiFsm  := Idle_s;

                -- coverage off
                when others => v.RiFsm := Idle_s; -- unreachable code, safe recovery
                -- coverage on

            end case;

            -- *** Assign to signal ***
            r_next(copy) <= v;

        end process;

        -- *** Outputs ***
        Syn_Next(copy)   <= r_vote(copy).SynNxt;
        Blk_Done(copy)   <= r_vote(copy).Done;
        Stg_Write(copy)  <= r_vote(copy).StgWr;
        Stg_Index(copy)  <= toUslv(r_vote(copy).StgIdx, max(log2ceil(Depth_c), 1));
        Stg_Lambda(copy) <= r_vote(copy).StgL;
        Stg_Omega(copy)  <= r_vote(copy).StgO;
        Stg_Deg(copy)    <= toUslv(r_vote(copy).StgDeg, log2ceil(T_g + 1));
        Stg_Fail(copy)   <= r_vote(copy).StgF;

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
                    r(i).BlkFsm <= Idle_s;
                    r(i).BufOk  <= '0';
                    r(i).RiFsm  <= Idle_s;
                    r(i).SynNxt <= '0';
                    r(i).Done   <= '0';
                    r(i).StgWr  <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;
