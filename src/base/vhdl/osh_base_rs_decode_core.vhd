---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Reed-Solomon decoder over GF(2^m) for a stream of symbols, with symbol interleaving, shortened
-- blocks and an optional dual basis representation (e.g. CCSDS 131.0-B-5 section 4). It corrects
-- up to t symbol errors per codeword and reports the corrected symbols and uncorrectable codewords.
--
-- Documentation: doc/base/osh_base_rs_decode.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_rs_decode of Open Logic.
-- Wrappers:
--   osh_base_rs_decode               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_rs_decode_dtmr          ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_gf.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_rs_decode_core is
    generic (
        FieldPolynomial_g : std_logic_vector;
        CodewordSymbols_g : positive;
        DataSymbols_g     : positive;
        FirstRoot_g       : natural    := 0;
        RootStep_g        : positive   := 1;
        InterleaveDepth_g : positive   := 1;
        DualBasis_g       : natural    := 0;
        OutputParity_g    : boolean    := false;
        RamStyle_g        : string     := "auto";
        RamBehavior_g     : string     := "RBW";
        Tmr_g             : tmr_mode_t := TmrNone_c;
        RamTmr_g          : boolean    := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Signals
        Clk                  : in    std_logic;
        Rst                  : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid             : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready             : out   tmr_sl_t(Tmr_g'range);
        In_Data              : in    tmr_slv_t(Tmr_g'range)(FieldPolynomial_g'length - 1 downto 0);
        In_Last              : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        -- Output
        Out_Valid            : out   tmr_sl_t(Tmr_g'range);
        Out_Ready            : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data             : out   tmr_slv_t(Tmr_g'range)(FieldPolynomial_g'length - 1 downto 0);
        Out_Parity           : out   tmr_sl_t(Tmr_g'range);
        Out_Last             : out   tmr_sl_t(Tmr_g'range);
        -- Status (one pulse per codeword)
        Status_Valid         : out   tmr_sl_t(Tmr_g'range);
        Status_Last          : out   tmr_sl_t(Tmr_g'range);
        Status_Corrected     : out   tmr_slv_t(Tmr_g'range)(log2ceil((CodewordSymbols_g - DataSymbols_g) / 2 + 1) - 1 downto 0);
        Status_Uncorrectable : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_rs_decode_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string                             := "osh_base_rs_decode";
    constant M_c          : positive                           := FieldPolynomial_g'length;
    constant Poly_c       : std_logic_vector(M_c - 1 downto 0) := FieldPolynomial_g;
    constant Order_c      : positive                           := 2**M_c - 1;
    constant Roots_c      : natural                            := CodewordSymbols_g - DataSymbols_g;
    constant T_c          : natural                            := Roots_c / 2;
    constant Depth_c      : positive                           := InterleaveDepth_g;
    constant MaxBlock_c   : positive                           := Depth_c * CodewordSymbols_g;
    constant MinBlock_c   : positive                           := Depth_c * (Roots_c + 1);
    constant Checks_c     : positive                           := Depth_c * Roots_c;
    constant RamDepth_c   : positive                           := 2**log2ceil(2 * MaxBlock_c);
    constant AddrBits_c   : positive                           := log2ceil(RamDepth_c);
    constant CntBits_c    : positive                           := log2ceil(T_c + 1);
    constant DescDepth_c  : positive                           := 4;

    -- Exponent j0 of the first root as a power of beta = alpha^RootStep_g: alpha^(b0 + i*gamma) = beta^(j0 + i)
    function firstRootIndex return natural is
    begin

        for j in 0 to Order_c - 1 loop
            if (j * RootStep_g) mod Order_c = FirstRoot_g mod Order_c then
                return j;
            end if;
        end loop;

        return 0;
    end function;

    constant J0_c : natural := firstRootIndex;

    -- beta^e as a vector
    function betaPow (e : integer) return std_logic_vector is
    begin
        return gfAlphaPow((RootStep_g mod Order_c) * (e mod Order_c), Poly_c);
    end function;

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
    constant InvTable_c : IntegerArray_t(0 to Order_c) := gfInvTable(Poly_c);

    -- Constant factors (powers of beta)
    constant One_c        : std_logic_vector(M_c - 1 downto 0) := std_logic_vector(to_unsigned(1, M_c));
    constant BetaInv_c    : std_logic_vector(M_c - 1 downto 0) := betaPow(-1);
    constant BetaInvJ0_c  : std_logic_vector(M_c - 1 downto 0) := betaPow(-J0_c);
    constant Beta_c       : std_logic_vector(M_c - 1 downto 0) := betaPow(1);
    constant BetaJ0_c     : std_logic_vector(M_c - 1 downto 0) := betaPow(J0_c);
    constant ForneyStep_c : std_logic_vector(M_c - 1 downto 0) := betaPow(J0_c + Roots_c);

    -- Step of the Chien search per coefficient: beta^k
    function chienSteps return IntegerArray_t is
        variable S_v : IntegerArray_t(0 to T_c);
    begin

        for k in 0 to T_c loop
            S_v(k) := to_integer(unsigned(betaPow(k)));
        end loop;

        return S_v;
    end function;

    constant ChienStep_c : IntegerArray_t(0 to T_c) := chienSteps;

    -- *** Types ***
    subtype Symbol_t is std_logic_vector(M_c - 1 downto 0);

    type Lambda_t is array (0 to T_c) of Symbol_t;

    type Omega_t is array (0 to T_c - 1) of Symbol_t;

    -- Search state of one codeword: locator and evaluator coefficients scaled to the current position, Forney factor
    type Search_r is record
        Lam  : Lambda_t;
        Om   : Omega_t;
        Fac  : Symbol_t;
        Deg  : natural range 0 to T_c;
        Fail : std_logic;
    end record;

    type SearchChain_t is array (0 to Depth_c - 1) of Search_r;

    type Count_t is array (0 to Depth_c - 1) of natural range 0 to T_c;

    -- Block descriptor
    type Desc_r is record
        Base  : unsigned(AddrBits_c - 1 downto 0);
        Len   : natural range 0 to MaxBlock_c;
        Good  : std_logic;
        Scale : Symbol_t;
        ScJ0  : Symbol_t;
        Done  : std_logic;
    end record;

    type DescArray_t is array (0 to DescDepth_c - 1) of Desc_r;

    -- Pipeline stage of the correction path
    type Stage_r is record
        Valid  : std_logic;
        Cw     : natural range 0 to Depth_c - 1;
        First  : std_logic;
        Check  : std_logic;
        Output : std_logic;
        LastO  : std_logic;
        LastP  : std_logic;
        Good   : std_logic;
        Deg    : natural range 0 to T_c;
        Fail   : std_logic;
        SumL   : Symbol_t;
        SumOdd : Symbol_t;
        SumOm  : Symbol_t;
        Fac    : Symbol_t;
        Prod   : Symbol_t;
        Inv    : Symbol_t;
        Data   : Symbol_t;
    end record;

    -- Status of the codewords of one block
    type Status_r is record
        Uncorr : std_logic_vector(0 to Depth_c - 1);
        Corr   : Count_t;
        Target : natural range 0 to 255;
    end record;

    type StatusArray_t is array (0 to 1) of Status_r;

    type OutFsm_t is (Idle_s, Run_s);

    function toStdl (b : boolean) return std_logic is
    begin
        if b then
            return '1';
        end if;
        return '0';
    end function;

    -- *** Two Process Record ***
    type TwoProcess_r is record
        -- Input
        InCount   : natural range 0 to MaxBlock_c - 1;
        InSlot    : natural range 0 to Depth_c - 1;
        InBase    : unsigned(AddrBits_c - 1 downto 0);
        WrAddr    : unsigned(AddrBits_c - 1 downto 0);
        RunA      : Symbol_t;
        RunB      : Symbol_t;
        Occ       : natural range 0 to RamDepth_c;
        -- Descriptors
        Desc      : DescArray_t;
        DescWr    : natural range 0 to DescDepth_c - 1;
        DescKes   : natural range 0 to DescDepth_c - 1;
        DescOut   : natural range 0 to DescDepth_c - 1;
        DescCount : natural range 0 to DescDepth_c;
        KesCount  : natural range 0 to DescDepth_c;
        -- Staging of the key equation results
        StgFull   : std_logic;
        -- Output
        OutFsm    : OutFsm_t;
        OutPos    : natural range 0 to MaxBlock_c - 1;
        OutCw     : natural range 0 to Depth_c - 1;
        OutBase   : unsigned(AddrBits_c - 1 downto 0);
        OutLen    : natural range 0 to MaxBlock_c;
        OutGood   : std_logic;
        ChkStart  : natural range 0 to MaxBlock_c;
        Chain     : SearchChain_t;
        S1        : Stage_r;
        S2        : Stage_r;
        S3        : Stage_r;
        CwRoots   : Count_t;
        CwChanged : Count_t;
        CwDeg     : Count_t;
        CwFail    : std_logic_vector(0 to Depth_c - 1);
        -- Status
        Status    : StatusArray_t;
        StWr      : natural range 0 to 1;
        StRd      : natural range 0 to 1;
        StCount   : natural range 0 to 2;
        StEmit    : natural range 0 to Depth_c;
        Pushed    : natural range 0 to 255;
        Accepted  : natural range 0 to 255;
        StValid   : std_logic;
        StLast    : std_logic;
        StCorr    : natural range 0 to T_c;
        StUncorr  : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Desc_r) return Desc_r is
    begin
        return (
            Base  => tmrVote(a.Base, b.Base, c.Base),
            Len   => tmrVote(a.Len, b.Len, c.Len),
            Good  => tmrVote(a.Good, b.Good, c.Good),
            Scale => tmrVote(a.Scale, b.Scale, c.Scale),
            ScJ0  => tmrVote(a.ScJ0, b.ScJ0, c.ScJ0),
            Done  => tmrVote(a.Done, b.Done, c.Done)
        );
    end function;

    function tmrVote (a, b, c : DescArray_t) return DescArray_t is
        variable Result_v : DescArray_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : OutFsm_t) return OutFsm_t is
    begin
        return OutFsm_t'val(tmrVote(OutFsm_t'pos(a), OutFsm_t'pos(b), OutFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : Lambda_t) return Lambda_t is
        variable Result_v : Lambda_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Omega_t) return Omega_t is
        variable Result_v : Omega_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Search_r) return Search_r is
    begin
        return (
            Lam  => tmrVote(a.Lam, b.Lam, c.Lam),
            Om   => tmrVote(a.Om, b.Om, c.Om),
            Fac  => tmrVote(a.Fac, b.Fac, c.Fac),
            Deg  => tmrVote(a.Deg, b.Deg, c.Deg),
            Fail => tmrVote(a.Fail, b.Fail, c.Fail)
        );
    end function;

    function tmrVote (a, b, c : SearchChain_t) return SearchChain_t is
        variable Result_v : SearchChain_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Stage_r) return Stage_r is
    begin
        return (
            Valid  => tmrVote(a.Valid, b.Valid, c.Valid),
            Cw     => tmrVote(a.Cw, b.Cw, c.Cw),
            First  => tmrVote(a.First, b.First, c.First),
            Check  => tmrVote(a.Check, b.Check, c.Check),
            Output => tmrVote(a.Output, b.Output, c.Output),
            LastO  => tmrVote(a.LastO, b.LastO, c.LastO),
            LastP  => tmrVote(a.LastP, b.LastP, c.LastP),
            Good   => tmrVote(a.Good, b.Good, c.Good),
            Deg    => tmrVote(a.Deg, b.Deg, c.Deg),
            Fail   => tmrVote(a.Fail, b.Fail, c.Fail),
            SumL   => tmrVote(a.SumL, b.SumL, c.SumL),
            SumOdd => tmrVote(a.SumOdd, b.SumOdd, c.SumOdd),
            SumOm  => tmrVote(a.SumOm, b.SumOm, c.SumOm),
            Fac    => tmrVote(a.Fac, b.Fac, c.Fac),
            Prod   => tmrVote(a.Prod, b.Prod, c.Prod),
            Inv    => tmrVote(a.Inv, b.Inv, c.Inv),
            Data   => tmrVote(a.Data, b.Data, c.Data)
        );
    end function;

    function tmrVote (a, b, c : Count_t) return Count_t is
        variable Result_v : Count_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Status_r) return Status_r is
    begin
        return (
            Uncorr => tmrVote(a.Uncorr, b.Uncorr, c.Uncorr),
            Corr   => tmrVote(a.Corr, b.Corr, c.Corr),
            Target => tmrVote(a.Target, b.Target, c.Target)
        );
    end function;

    function tmrVote (a, b, c : StatusArray_t) return StatusArray_t is
        variable Result_v : StatusArray_t;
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
            InCount   => tmrVote(Regs(0).InCount, Regs(1).InCount, Regs(2).InCount),
            InSlot    => tmrVote(Regs(0).InSlot, Regs(1).InSlot, Regs(2).InSlot),
            InBase    => tmrVote(Regs(0).InBase, Regs(1).InBase, Regs(2).InBase),
            WrAddr    => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
            RunA      => tmrVote(Regs(0).RunA, Regs(1).RunA, Regs(2).RunA),
            RunB      => tmrVote(Regs(0).RunB, Regs(1).RunB, Regs(2).RunB),
            Occ       => tmrVote(Regs(0).Occ, Regs(1).Occ, Regs(2).Occ),
            Desc      => tmrVote(Regs(0).Desc, Regs(1).Desc, Regs(2).Desc),
            DescWr    => tmrVote(Regs(0).DescWr, Regs(1).DescWr, Regs(2).DescWr),
            DescKes   => tmrVote(Regs(0).DescKes, Regs(1).DescKes, Regs(2).DescKes),
            DescOut   => tmrVote(Regs(0).DescOut, Regs(1).DescOut, Regs(2).DescOut),
            DescCount => tmrVote(Regs(0).DescCount, Regs(1).DescCount, Regs(2).DescCount),
            KesCount  => tmrVote(Regs(0).KesCount, Regs(1).KesCount, Regs(2).KesCount),
            StgFull   => tmrVote(Regs(0).StgFull, Regs(1).StgFull, Regs(2).StgFull),
            OutFsm    => tmrVote(Regs(0).OutFsm, Regs(1).OutFsm, Regs(2).OutFsm),
            OutPos    => tmrVote(Regs(0).OutPos, Regs(1).OutPos, Regs(2).OutPos),
            OutCw     => tmrVote(Regs(0).OutCw, Regs(1).OutCw, Regs(2).OutCw),
            OutBase   => tmrVote(Regs(0).OutBase, Regs(1).OutBase, Regs(2).OutBase),
            OutLen    => tmrVote(Regs(0).OutLen, Regs(1).OutLen, Regs(2).OutLen),
            OutGood   => tmrVote(Regs(0).OutGood, Regs(1).OutGood, Regs(2).OutGood),
            ChkStart  => tmrVote(Regs(0).ChkStart, Regs(1).ChkStart, Regs(2).ChkStart),
            Chain     => tmrVote(Regs(0).Chain, Regs(1).Chain, Regs(2).Chain),
            S1        => tmrVote(Regs(0).S1, Regs(1).S1, Regs(2).S1),
            S2        => tmrVote(Regs(0).S2, Regs(1).S2, Regs(2).S2),
            S3        => tmrVote(Regs(0).S3, Regs(1).S3, Regs(2).S3),
            CwRoots   => tmrVote(Regs(0).CwRoots, Regs(1).CwRoots, Regs(2).CwRoots),
            CwChanged => tmrVote(Regs(0).CwChanged, Regs(1).CwChanged, Regs(2).CwChanged),
            CwDeg     => tmrVote(Regs(0).CwDeg, Regs(1).CwDeg, Regs(2).CwDeg),
            CwFail    => tmrVote(Regs(0).CwFail, Regs(1).CwFail, Regs(2).CwFail),
            Status    => tmrVote(Regs(0).Status, Regs(1).Status, Regs(2).Status),
            StWr      => tmrVote(Regs(0).StWr, Regs(1).StWr, Regs(2).StWr),
            StRd      => tmrVote(Regs(0).StRd, Regs(1).StRd, Regs(2).StRd),
            StCount   => tmrVote(Regs(0).StCount, Regs(1).StCount, Regs(2).StCount),
            StEmit    => tmrVote(Regs(0).StEmit, Regs(1).StEmit, Regs(2).StEmit),
            Pushed    => tmrVote(Regs(0).Pushed, Regs(1).Pushed, Regs(2).Pushed),
            Accepted  => tmrVote(Regs(0).Accepted, Regs(1).Accepted, Regs(2).Accepted),
            StValid   => tmrVote(Regs(0).StValid, Regs(1).StValid, Regs(2).StValid),
            StLast    => tmrVote(Regs(0).StLast, Regs(1).StLast, Regs(2).StLast),
            StCorr    => tmrVote(Regs(0).StCorr, Regs(1).StCorr, Regs(2).StCorr),
            StUncorr  => tmrVote(Regs(0).StUncorr, Regs(1).StUncorr, Regs(2).StUncorr)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Instantiation Signals ***
    signal SynInReady : tmr_sl_t(Tmr_g'range);
    signal SynInValid : tmr_sl_t(Tmr_g'range);
    signal SynInData  : tmr_slv_t(Tmr_g'range)(M_c - 1 downto 0);
    signal SynInEnd   : tmr_sl_t(Tmr_g'range);
    signal SynValid   : tmr_sl_t(Tmr_g'range);
    signal SynData    : tmr_slv_t(Tmr_g'range)(Roots_c * M_c - 1 downto 0);
    signal SynNext    : tmr_sl_t(Tmr_g'range);
    signal BlkValid   : tmr_sl_t(Tmr_g'range);
    signal BlkGood    : tmr_sl_t(Tmr_g'range);
    signal BlkScale   : tmr_slv_t(Tmr_g'range)(M_c - 1 downto 0);
    signal BlkScaleJ0 : tmr_slv_t(Tmr_g'range)(M_c - 1 downto 0);
    signal BlkDone    : tmr_sl_t(Tmr_g'range);
    signal StgWrite   : tmr_sl_t(Tmr_g'range);
    signal StgIndex   : tmr_slv_t(Tmr_g'range)(max(log2ceil(Depth_c), 1) - 1 downto 0);
    signal StgLambda  : tmr_slv_t(Tmr_g'range)((T_c + 1) * M_c - 1 downto 0);
    signal StgOmega   : tmr_slv_t(Tmr_g'range)(T_c * M_c - 1 downto 0);
    signal StgDeg     : tmr_slv_t(Tmr_g'range)(log2ceil(T_c + 1) - 1 downto 0);
    signal StgFail    : tmr_sl_t(Tmr_g'range);
    signal StgFree    : tmr_sl_t(Tmr_g'range);
    signal RamWrEna   : tmr_sl_t(Tmr_g'range);
    signal RamWrAddr  : tmr_slv_t(Tmr_g'range)(AddrBits_c - 1 downto 0);
    signal RamRdEna   : tmr_sl_t(Tmr_g'range);
    signal RamRdAddr  : tmr_slv_t(Tmr_g'range)(AddrBits_c - 1 downto 0);
    signal RamRdData  : tmr_slv_t(Tmr_g'range)(M_c - 1 downto 0);
    signal PlInValid  : tmr_sl_t(Tmr_g'range);
    signal PlInReady  : tmr_sl_t(Tmr_g'range);
    signal PlInData   : tmr_slv_t(Tmr_g'range)(M_c + 1 downto 0);
    signal PlOutData  : tmr_slv_t(Tmr_g'range)(M_c + 1 downto 0);
    signal PlOutValid : tmr_sl_t(Tmr_g'range);

    -- Staging of the key equation results, one entry per codeword (written by the key equation solver)
    -- Result staging registers
    type StgDeg_t is array (0 to Depth_c - 1) of natural range 0 to T_c;
    type StgLambda_t is array (0 to Depth_c - 1) of Lambda_t;
    type StgOmega_t is array (0 to Depth_c - 1) of Omega_t;

    type Staging_r is record
        L : StgLambda_t;
        O : StgOmega_t;
        D : StgDeg_t;
        F : std_logic_vector(0 to Depth_c - 1);
    end record;

    type Staging_t is array (natural range <>) of Staging_r;

    function tmrVote (a, b, c : StgLambda_t) return StgLambda_t is
        variable Result_v : StgLambda_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : StgOmega_t) return StgOmega_t is
        variable Result_v : StgOmega_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : StgDeg_t) return StgDeg_t is
        variable Result_v : StgDeg_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function vote (
        Regs   : Staging_t;
        Bypass : std_logic) return Staging_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            L => tmrVote(Regs(0).L, Regs(1).L, Regs(2).L),
            O => tmrVote(Regs(0).O, Regs(1).O, Regs(2).O),
            D => tmrVote(Regs(0).D, Regs(1).D, Regs(2).D),
            F => tmrVote(Regs(0).F, Regs(1).F, Regs(2).F)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal rs      : Staging_t(0 to RegCopies_c - 1);
    signal rs_vote : Staging_t(Tmr_g'range);
    signal rs_next : Staging_t(Tmr_g'range);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next    : signal is Keep_c;
    attribute dont_touch of rs, rs_vote, rs_next : signal is Keep_c;
    attribute preserve of r                      : signal is Keep_c;
    attribute preserve of rs                     : signal is Keep_c;
    attribute dont_merge of r                    : signal is Keep_c;
    attribute dont_merge of rs                   : signal is Keep_c;
    attribute syn_preserve of r                  : signal is KeepInt_c;
    attribute syn_preserve of rs                 : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next         : signal is KeepInt_c;
    attribute syn_keep of rs_vote, rs_next       : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_rs_decode_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

    assert CodewordSymbols_g <= Order_c and DataSymbols_g < CodewordSymbols_g
        report errorMessage(EntityName_c, "require DataSymbols_g < CodewordSymbols_g <= 2^m - 1")
        severity failure;

    assert Roots_c mod 2 = 0
        report errorMessage(EntityName_c, "CodewordSymbols_g - DataSymbols_g must be even")
        severity failure;

    assert (J0_c * RootStep_g) mod Order_c = FirstRoot_g mod Order_c
        report errorMessage(EntityName_c, "RootStep_g must be coprime to 2^m - 1")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy)  <= vote(r, Bypass(copy));
        rs_vote(copy) <= vote(rs, Bypass(copy));

        -- synthesis translate_off
        p_assert : process (Clk) is
        begin
            if rising_edge(Clk) then
                if Rst(copy) = '0' and In_Valid(copy) = '1' and In_Ready(copy) = '1' and In_Last(copy) = '1' and r_vote(copy).InSlot /= Depth_c - 1 then
                    assert false
                        report errorMessage(EntityName_c, "block length is not a multiple of InterleaveDepth_g, " &
                               "all codewords of the block are reported uncorrectable")
                        severity warning;
                end if;
                if Rst(copy) = '0' and BlkDone(copy) = '1' and r_vote(copy).KesCount = 0 then
                    assert false
                        report errorMessage(EntityName_c, "internal error: key equation solver done without a block")
                        severity error;
                end if;
            end if;
        end process;

        -- synthesis translate_on

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v       : TwoProcess_r;
            variable InReady_v  : std_logic;
            variable Accept_v   : boolean;
            variable End_v      : boolean;
            variable Len_v      : natural range 0 to MaxBlock_c;
            variable NextSlot_v : natural range 0 to Depth_c;
            variable Adv_v      : boolean;
            variable Head_v     : Search_r;
            variable Upd_v      : Search_r;
            variable Issue_v    : boolean;
            variable SumL_v     : Symbol_t;
            variable SumOdd_v   : Symbol_t;
            variable SumOm_v    : Symbol_t;
            variable Err_v      : Symbol_t;
            variable Root_v     : boolean;
            variable Roots_v    : Count_t;
            variable Changed_v  : Count_t;
            variable Deg_v      : Count_t;
            variable Fail_v     : std_logic_vector(0 to Depth_c - 1);
            variable Cw_v       : natural range 0 to Depth_c - 1;
            variable OutData_v  : Symbol_t;
            variable Diff_v     : natural range 0 to 255;
        begin
            -- *** Keep two process variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Input: buffer, syndromes, block descriptors ***
            InReady_v := '0';
            if SynInReady(copy) = '1' and c.Occ < RamDepth_c and c.DescCount < DescDepth_c then
                InReady_v := '1';
            end if;
            Accept_v := InReady_v = '1' and In_Valid(copy) = '1';
            End_v    := Accept_v and (In_Last(copy) = '1' or c.InCount = MaxBlock_c - 1);
            Len_v    := c.InCount + 1;

            NextSlot_v := c.InSlot + 1;
            if NextSlot_v = Depth_c then
                NextSlot_v := 0;
            end if;

            if Accept_v then
                v.WrAddr := c.WrAddr + 1;
                v.InSlot := NextSlot_v;
                v.Occ    := v.Occ + 1;
                -- Running powers for the scaling of the syndromes: beta^-ntx and beta^-(j0 ntx)
                if c.InSlot = Depth_c - 1 then
                    v.RunA := gfMult(c.RunA, BetaInv_c, Poly_c);
                    v.RunB := gfMult(c.RunB, BetaInvJ0_c, Poly_c);
                end if;
                if End_v then
                    v.Desc(c.DescWr).Base := c.InBase;
                    v.Desc(c.DescWr).Len  := Len_v;
                    v.Desc(c.DescWr).Done := '0';
                    -- InSlot is the position of the symbol in its group of I (no modulo of the length)
                    if c.InSlot = Depth_c - 1 and c.InCount >= MinBlock_c - 1 then
                        v.Desc(c.DescWr).Good := '1';
                    else
                        v.Desc(c.DescWr).Good := '0';
                    end if;
                    -- f = beta^-(ntx-1) and f^j0
                    v.Desc(c.DescWr).Scale := gfMult(v.RunA, Beta_c, Poly_c);
                    v.Desc(c.DescWr).ScJ0  := gfMult(v.RunB, BetaJ0_c, Poly_c);
                    v.DescWr               := (c.DescWr + 1) mod DescDepth_c;
                    v.DescCount            := v.DescCount + 1;
                    v.KesCount             := v.KesCount + 1;
                    v.InCount              := 0;
                    v.InSlot               := 0;
                    v.InBase               := c.WrAddr + 1;
                    v.RunA                 := One_c;
                    v.RunB                 := One_c;
                else
                    v.InCount := c.InCount + 1;
                end if;
            end if;

            In_Ready(copy)   <= InReady_v;
            RamWrEna(copy)   <= '0';
            SynInValid(copy) <= '0';
            SynInEnd(copy)   <= '0';
            if Accept_v then
                RamWrEna(copy)   <= '1';
                SynInValid(copy) <= '1';
            end if;
            if End_v then
                SynInEnd(copy) <= '1';
            end if;
            SynInData(copy) <= gfMatMult(FromDual_c, In_Data(copy));

            -- *** Key equation solver: block handshake ***
            -- Blk_Done is a registered pulse, one per block the solver took while KesCount > 0, so KesCount > 0 whenever
            -- it is set (checked in p_assert). The count check is redundant in hardware; it keeps the constrained counter
            -- in range in simulation, where Blk_Done falls one delta cycle after r.KesCount changes at the clock edge.
            if BlkDone(copy) = '1' and c.KesCount > 0 then
                v.Desc(c.DescKes).Done := '1';
                if c.Desc(c.DescKes).Good = '1' then
                    v.StgFull := '1';
                end if;
                v.DescKes  := (c.DescKes + 1) mod DescDepth_c;
                v.KesCount := v.KesCount - 1;
            end if;

            -- *** Correction path: issue one position per cycle while the output accepts data ***
            -- A full status queue holds the last position of a block in stage 3
            Adv_v    := PlInReady(copy) = '1' and not (c.S3.Valid = '1' and c.S3.LastP = '1' and c.StCount = 2);
            Issue_v  := false;
            SumL_v   := (others => '0');
            SumOdd_v := (others => '0');
            SumOm_v  := (others => '0');
            Head_v   := c.Chain(0);
            Upd_v    := c.Chain(0);

            case c.OutFsm is

                when Idle_s =>
                    if c.DescCount > 0 and c.Desc(c.DescOut).Done = '1' then
                        v.OutFsm   := Run_s;
                        v.OutPos   := 0;
                        v.OutCw    := 0;
                        v.OutBase  := c.Desc(c.DescOut).Base;
                        v.OutLen   := c.Desc(c.DescOut).Len;
                        v.OutGood  := c.Desc(c.DescOut).Good;
                        v.ChkStart := c.Desc(c.DescOut).Len - minimum(c.Desc(c.DescOut).Len, Checks_c);
                    end if;

                when Run_s =>
                    if Adv_v then
                        Issue_v := true;
                        -- Search state of the codeword: from the key equation solver at its first position
                        if c.OutPos < Depth_c then
                            Head_v.Lam  := rs_vote(copy).L(c.OutCw);
                            Head_v.Om   := rs_vote(copy).O(c.OutCw);
                            Head_v.Fac  := One_c;
                            Head_v.Deg  := rs_vote(copy).D(c.OutCw);
                            Head_v.Fail := rs_vote(copy).F(c.OutCw);
                        end if;

                        -- Lambda(beta^u), its odd part and Omega_h(beta^u) (Chien search)
                        for k in 0 to T_c loop
                            SumL_v := SumL_v xor Head_v.Lam(k);
                            if k mod 2 = 1 then
                                SumOdd_v := SumOdd_v xor Head_v.Lam(k);
                            end if;
                        end loop;

                        for k in 0 to T_c - 1 loop
                            SumOm_v := SumOm_v xor Head_v.Om(k);
                        end loop;

                        -- Next position of this codeword
                        Upd_v := Head_v;

                        for k in 0 to T_c loop
                            Upd_v.Lam(k) := gfMult(Head_v.Lam(k), std_logic_vector(to_unsigned(ChienStep_c(k), M_c)), Poly_c);
                        end loop;

                        for k in 0 to T_c - 1 loop
                            Upd_v.Om(k) := gfMult(Head_v.Om(k), std_logic_vector(to_unsigned(ChienStep_c(k), M_c)), Poly_c);
                        end loop;

                        Upd_v.Fac := gfMult(Head_v.Fac, ForneyStep_c, Poly_c);
                        if c.OutGood = '1' then
                            v.Chain := c.Chain(1 to Depth_c - 1) & Upd_v;
                        end if;
                        -- The staging is free once all codewords of a good block have taken their entries
                        if c.OutGood = '1' and c.OutPos = Depth_c - 1 then
                            v.StgFull := '0';
                        end if;
                        v.Occ := v.Occ - 1;
                        -- Counters
                        if c.OutCw = Depth_c - 1 then
                            v.OutCw := 0;
                        else
                            v.OutCw := c.OutCw + 1;
                        end if;
                        if c.OutPos = c.OutLen - 1 then
                            -- Next block directly if it is ready, so that blocks follow without a gap
                            v.DescOut   := (c.DescOut + 1) mod DescDepth_c;
                            v.DescCount := v.DescCount - 1;
                            v.OutFsm    := Idle_s;
                            if v.DescCount > 0 and v.Desc(v.DescOut).Done = '1' then
                                v.OutFsm   := Run_s;
                                v.OutPos   := 0;
                                v.OutCw    := 0;
                                v.OutBase  := v.Desc(v.DescOut).Base;
                                v.OutLen   := v.Desc(v.DescOut).Len;
                                v.OutGood  := v.Desc(v.DescOut).Good;
                                v.ChkStart := v.Desc(v.DescOut).Len - minimum(v.Desc(v.DescOut).Len, Checks_c);
                            end if;
                        else
                            v.OutPos := c.OutPos + 1;
                        end if;
                    end if;

                -- coverage off
                when others => v.OutFsm := Idle_s; -- unreachable code, safe recovery
                -- coverage on

            end case;

            RamRdEna(copy) <= '0';
            if Issue_v then
                RamRdEna(copy) <= '1';
            end if;
            RamRdAddr(copy) <= std_logic_vector(c.OutBase + c.OutPos);

            -- *** Pipeline ***
            if Adv_v then
                -- Stage 1: position issued, data read from the buffer
                v.S1.Valid := '0';
                if Issue_v then
                    v.S1.Valid := '1';
                    v.S1.Cw    := c.OutCw;
                    v.S1.First := toStdl(c.OutPos < Depth_c);
                    v.S1.Check := toStdl(c.OutPos >= c.ChkStart);
                    v.S1.LastP := toStdl(c.OutPos = c.OutLen - 1);
                    if OutputParity_g then
                        v.S1.Output := '1';
                        v.S1.LastO  := v.S1.LastP;
                    else
                        v.S1.Output := toStdl(c.OutPos < c.ChkStart);
                        v.S1.LastO  := toStdl(c.OutPos = c.ChkStart - 1);
                    end if;
                    v.S1.Good   := c.OutGood;
                    v.S1.Deg    := Head_v.Deg;
                    v.S1.Fail   := Head_v.Fail;
                    v.S1.SumL   := SumL_v;
                    v.S1.SumOdd := SumOdd_v;
                    v.S1.SumOm  := SumOm_v;
                    v.S1.Fac    := Head_v.Fac;
                end if;
                -- Stage 2: Forney numerator and inverse of the denominator
                v.S2      := c.S1;
                v.S2.Data := RamRdData(copy);
                v.S2.Prod := gfMult(c.S1.Fac, c.S1.SumOm, Poly_c);
                v.S2.Inv  := std_logic_vector(to_unsigned(InvTable_c(to_integer(unsigned(c.S1.SumOdd))), M_c));
                -- Stage 3: error value
                v.S3      := c.S2;
                v.S3.Prod := gfMult(c.S2.Prod, c.S2.Inv, Poly_c);
            end if;

            -- Stage 3 output: correction, counters, status
            Root_v    := c.S3.Valid = '1' and c.S3.Good = '1' and c.S3.Fail = '0' and unsigned(c.S3.SumL) = 0;
            Err_v     := c.S3.Prod;
            OutData_v := c.S3.Data;
            if Root_v then
                OutData_v := c.S3.Data xor gfMatMult(ToDual_c, Err_v);
            end if;

            PlInValid(copy) <= c.S3.Valid and c.S3.Output;
            PlInData(copy)  <= c.S3.LastO & c.S3.Check & OutData_v;

            Roots_v   := c.CwRoots;
            Changed_v := c.CwChanged;
            Deg_v     := c.CwDeg;
            Fail_v    := c.CwFail;
            Cw_v      := c.S3.Cw;
            if Adv_v and c.S3.Valid = '1' then
                -- The first position of a codeword starts its counters
                if c.S3.First = '1' then
                    Roots_v(Cw_v)   := 0;
                    Changed_v(Cw_v) := 0;
                    Deg_v(Cw_v)     := c.S3.Deg;
                    Fail_v(Cw_v)    := c.S3.Fail or not c.S3.Good;
                end if;
                if Root_v then
                    if Roots_v(Cw_v) < T_c then
                        Roots_v(Cw_v) := Roots_v(Cw_v) + 1;
                    else
                        Fail_v(Cw_v) := '1';
                    end if;
                    -- A multiple root gives the error value zero; the codeword fails through the root count
                    if unsigned(Err_v) /= 0 and Changed_v(Cw_v) < T_c then
                        Changed_v(Cw_v) := Changed_v(Cw_v) + 1;
                    end if;
                end if;
                v.CwRoots   := Roots_v;
                v.CwChanged := Changed_v;
                v.CwDeg     := Deg_v;
                v.CwFail    := Fail_v;
                if c.S3.Output = '1' and c.S3.LastO = '1' then
                    v.Pushed := (c.Pushed + 1) mod 256;
                end if;
                -- Status of the block after its last position
                if c.S3.LastP = '1' then

                    for cw in 0 to Depth_c - 1 loop
                        if c.S3.Good = '0' then
                            v.Status(c.StWr).Uncorr(cw) := '1';
                            v.Status(c.StWr).Corr(cw)   := 0;
                        else
                            if Fail_v(cw) = '1' or Roots_v(cw) /= Deg_v(cw) then
                                v.Status(c.StWr).Uncorr(cw) := '1';
                            else
                                v.Status(c.StWr).Uncorr(cw) := '0';
                            end if;
                            v.Status(c.StWr).Corr(cw) := Changed_v(cw);
                        end if;
                    end loop;

                    v.Status(c.StWr).Target := v.Pushed;
                    v.StWr                  := 1 - c.StWr;
                    v.StCount               := v.StCount + 1;
                end if;
            end if;

            -- *** Status: one pulse per codeword after the last output symbol of the block was accepted ***
            if PlOutValid(copy) = '1' and Out_Ready(copy) = '1' and PlOutData(copy)(M_c + 1) = '1' then
                v.Accepted := (c.Accepted + 1) mod 256;
            end if;
            v.StValid := '0';
            v.StLast  := '0';
            if c.StCount > 0 then
                Diff_v := (c.Accepted - c.Status(c.StRd).Target) mod 256;
                if Diff_v < 128 then
                    v.StValid  := '1';
                    v.StCorr   := c.Status(c.StRd).Corr(c.StEmit);
                    v.StUncorr := c.Status(c.StRd).Uncorr(c.StEmit);
                    if c.StEmit = Depth_c - 1 then
                        v.StLast  := '1';
                        v.StEmit  := 0;
                        v.StRd    := 1 - c.StRd;
                        v.StCount := v.StCount - 1;
                    else
                        v.StEmit := c.StEmit + 1;
                    end if;
                end if;
            end if;

            -- *** Assign to signal ***
            r_next(copy) <= v;

        end process;

        -- *** Outputs ***
        Status_Valid(copy)         <= r_vote(copy).StValid;
        Status_Last(copy)          <= r_vote(copy).StLast;
        Status_Corrected(copy)     <= std_logic_vector(to_unsigned(r_vote(copy).StCorr, CntBits_c));
        Status_Uncorrectable(copy) <= r_vote(copy).StUncorr;
        BlkValid(copy)             <= '1' when r_vote(copy).KesCount > 0 else '0';
        BlkGood(copy)              <= r_vote(copy).Desc(r_vote(copy).DescKes).Good;
        BlkScale(copy)             <= r_vote(copy).Desc(r_vote(copy).DescKes).Scale;
        BlkScaleJ0(copy)           <= r_vote(copy).Desc(r_vote(copy).DescKes).ScJ0;
        StgFree(copy)              <= not r_vote(copy).StgFull;
        RamWrAddr(copy)            <= std_logic_vector(r_vote(copy).WrAddr);

        -- *** Staging registers (written by the key equation solver) ***
        p_stg : process (all) is
            variable c, v  : Staging_r;
            variable Idx_v : natural range 0 to Depth_c - 1;
        begin
            c     := rs_vote(copy);
            v     := c;
            Idx_v := 0;
            if StgWrite(copy) = '1' then
                Idx_v := fromUslv(StgIndex(copy));

                for k in 0 to T_c loop
                    v.L(Idx_v)(k) := StgLambda(copy)((k + 1) * M_c - 1 downto k * M_c);
                end loop;

                for k in 0 to T_c - 1 loop
                    v.O(Idx_v)(k) := StgOmega(copy)((k + 1) * M_c - 1 downto k * M_c);
                end loop;

                v.D(Idx_v) := fromUslv(StgDeg(copy));
                v.F(Idx_v) := StgFail(copy);
            end if;
            rs_next(copy) <= v;
        end process;

        Out_Valid(copy)  <= PlOutValid(copy);
        Out_Data(copy)   <= PlOutData(copy)(M_c - 1 downto 0);
        Out_Parity(copy) <= PlOutData(copy)(M_c);
        Out_Last(copy)   <= PlOutData(copy)(M_c + 1);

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
                    r(i).InCount   <= 0;
                    r(i).InSlot    <= 0;
                    r(i).InBase    <= (others => '0');
                    r(i).WrAddr    <= (others => '0');
                    r(i).RunA      <= std_logic_vector(to_unsigned(1, M_c));
                    r(i).RunB      <= std_logic_vector(to_unsigned(1, M_c));
                    r(i).Occ       <= 0;
                    r(i).DescWr    <= 0;
                    r(i).DescKes   <= 0;
                    r(i).DescOut   <= 0;
                    r(i).DescCount <= 0;
                    r(i).KesCount  <= 0;
                    r(i).StgFull   <= '0';
                    r(i).OutFsm    <= Idle_s;
                    r(i).S1.Valid  <= '0';
                    r(i).S2.Valid  <= '0';
                    r(i).S3.Valid  <= '0';
                    r(i).StWr      <= 0;
                    r(i).StRd      <= 0;
                    r(i).StCount   <= 0;
                    r(i).StEmit    <= 0;
                    r(i).Pushed    <= 0;
                    r(i).Accepted  <= 0;
                    r(i).StValid   <= '0';
                    r(i).StLast    <= '0';
                end if;
            end if;
        end process;

    end generate;

    g_reg_stg : for i in rs'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_stg : process (Clk) is
        begin
            if rising_edge(Clk) then
                rs(i) <= rs_next(Src_c);
            end if;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Instantiations
    -----------------------------------------------------------------------------------------------
    -- Buffer of the received symbols
    i_buffer : entity work.osh_base_ram_sdp_core
        generic map (
            Depth_g       => RamDepth_c,
            Width_g       => M_c,
            RamStyle_g    => RamStyle_g,
            RamBehavior_g => RamBehavior_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk     => Clk,
            Wr_Addr => RamWrAddr,
            Wr_Ena  => RamWrEna,
            Wr_Data => In_Data,
            Rd_Addr => RamRdAddr,
            Rd_Ena  => RamRdEna,
            Rd_Data => RamRdData
        );

    -- Syndromes
    i_syndrome : entity work.osh_base_private_rs_dec_syndrome_core
        generic map (
            FieldPolynomial_g => Poly_c,
            Roots_g           => Roots_c,
            J0_g              => J0_c,
            RootStep_g        => RootStep_g,
            InterleaveDepth_g => Depth_c,
            Tmr_g             => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Ready  => SynInReady,
            In_Valid  => SynInValid,
            In_Data   => SynInData,
            In_End    => SynInEnd,
            Out_Valid => SynValid,
            Out_Data  => SynData,
            Out_Next  => SynNext
        );

    -- Key equation solver
    i_kes : entity work.osh_base_private_rs_dec_kes_core
        generic map (
            FieldPolynomial_g => Poly_c,
            T_g               => T_c,
            InterleaveDepth_g => Depth_c,
            Tmr_g             => Tmr_g
        )
        port map (
            Clk         => Clk,
            Rst         => Rst,
            Syn_Valid   => SynValid,
            Syn_Data    => SynData,
            Syn_Next    => SynNext,
            Blk_Valid   => BlkValid,
            Blk_Good    => BlkGood,
            Blk_Scale   => BlkScale,
            Blk_ScaleJ0 => BlkScaleJ0,
            Blk_Done    => BlkDone,
            Stg_Free    => StgFree,
            Stg_Write   => StgWrite,
            Stg_Index   => StgIndex,
            Stg_Lambda  => StgLambda,
            Stg_Omega   => StgOmega,
            Stg_Deg     => StgDeg,
            Stg_Fail    => StgFail
        );

    -- Output register (registered ready for the correction pipeline)
    i_out : entity work.osh_base_pl_stage_core
        generic map (
            Width_g => M_c + 2,
            Tmr_g   => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Valid  => PlInValid,
            In_Ready  => PlInReady,
            In_Data   => PlInData,
            Out_Valid => PlOutValid,
            Out_Ready => Out_Ready,
            Out_Data  => PlOutData
        );

end architecture;
