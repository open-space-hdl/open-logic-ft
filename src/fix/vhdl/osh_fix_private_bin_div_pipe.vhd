---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Pipelined binary divider.
--
-- Pipeline without protection, derived from olo_fix_bin_div of Open Logic.
-- osh_fix_private_bin_div_core contains one pipeline per copy of the registers and votes the outputs.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_private_bin_div_pipe is
    generic (
        NumFmt_g   : string;
        DenomFmt_g : string;
        OutFmt_g   : string;
        Round_g    : string;
        Saturate_g : string
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    std_logic;
        -- Input
        In_Valid  : in    std_logic;
        In_Num    : in    std_logic_vector(fixFmtWidthFromString(NumFmt_g) - 1 downto 0);
        In_Denom  : in    std_logic_vector(fixFmtWidthFromString(DenomFmt_g) - 1 downto 0);
        -- Output
        Out_Valid : out   std_logic;
        Out_Quot  : out   std_logic_vector(fixFmtWidthFromString(OutFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_bin_div_pipe is

    -- Formats
    constant NumFmt_c   : FixFormat_t   := cl_fix_format_from_string(NumFmt_g);
    constant DenomFmt_c : FixFormat_t   := cl_fix_format_from_string(DenomFmt_g);
    constant OutFmt_c   : FixFormat_t   := cl_fix_format_from_string(OutFmt_g);
    constant Round_c    : FixRound_t    := cl_fix_round_from_string(Round_g);
    constant Saturate_c : FixSaturate_t := cl_fix_saturate_from_string(Saturate_g);

    -- constants
    constant FirstShift_c   : integer     := OutFmt_c.I;
    constant NumAbsFmt_c    : FixFormat_t := (0, NumFmt_c.I+NumFmt_c.S, NumFmt_c.F);
    constant DenomAbsFmt_c  : FixFormat_t := (0, DenomFmt_c.I+DenomFmt_c.S, DenomFmt_c.F);
    constant ResultIntFmt_c : FixFormat_t := (1, OutFmt_c.I+1, OutFmt_c.F+1);
    constant DenomCompFmt_c : FixFormat_t := (0, DenomAbsFmt_c.I+FirstShift_c, DenomAbsFmt_c.F-FirstShift_c);
    constant NumCompFmt_c   : FixFormat_t := (0, max(DenomCompFmt_c.I, NumAbsFmt_c.I), max(DenomCompFmt_c.F, NumAbsFmt_c.F));
    constant Iterations_c   : integer     := OutFmt_c.I+OutFmt_c.F+2;

    -- types
    type DenomComp_a is array (natural range <>) of std_logic_vector(cl_fix_width(DenomCompFmt_c)-1 downto 0);
    type NumComp_a is array (natural range <>) of std_logic_vector(cl_fix_width(NumCompFmt_c)-1 downto 0);
    type Result_a is array (natural range <>) of std_logic_vector(cl_fix_width(ResultIntFmt_c)-1 downto 0);

    -- Two process method
    type TwoProcess_r is record
        Valid      : std_logic_vector(0 to Iterations_c+3);
        Num_0      : std_logic_vector(In_Num'range);
        Denom_0    : std_logic_vector(In_Denom'range);
        OutNeg     : std_logic_vector(1 to Iterations_c+2);
        NumAbs_1   : std_logic_vector(cl_fix_width(NumAbsFmt_c)-1 downto 0);
        DenomAbs_1 : std_logic_vector(cl_fix_width(DenomAbsFmt_c)-1 downto 0);
        DenomComp  : DenomComp_a(2 to Iterations_c+2);
        NumComp    : NumComp_a(2 to Iterations_c+2);
        ResultInt  : Result_a(2 to Iterations_c+2);
        Out_Quot_N : std_logic_vector(cl_fix_width(OutFmt_c)-1 downto 0);
    end record;

    signal r, r_next : TwoProcess_r;

begin

    -- *** Combinatorial Process ***
    p_comb : process (all) is
        variable v                : TwoProcess_r;
        variable NumIn_DenomFmt_v : std_logic_vector(cl_fix_width(DenomCompFmt_c) -1 downto 0);
        variable NumSign_v        : std_logic;
        variable DenomSign_v      : std_logic;
        variable NextNumComp_v    : std_logic_vector(cl_fix_width(NumCompFmt_c)-1 downto 0);
        variable ResultUnsigned_v : std_logic_vector(cl_fix_width(ResultIntFmt_c)-1 downto 0);
    begin
        -- *** Hold variables stable ***
        v := r;

        -- *** Update Pipeline ***
        v.Valid(v.Valid'low+1 to v.Valid'high)             := r.Valid(r.Valid'low to r.Valid'high-1);
        v.OutNeg(v.OutNeg'low+1 to v.OutNeg'high)          := r.OutNeg(r.OutNeg'low to r.OutNeg'high-1);
        v.DenomComp(v.DenomComp'low+1 to v.DenomComp'high) := r.DenomComp(r.DenomComp'low to r.DenomComp'high-1);
        v.NumComp(v.NumComp'low+1 to v.NumComp'high)       := r.NumComp(r.NumComp'low to r.NumComp'high-1);

        -- *** Stage 0 (Input registers) ***
        v.Valid(0) := In_Valid;
        v.Num_0    := In_Num;
        v.Denom_0  := In_Denom;

        -- *** Stage 1 (Remove Sign) ***
        v.NumAbs_1   := cl_fix_abs(r.Num_0, NumFmt_c, NumAbsFmt_c);
        v.DenomAbs_1 := cl_fix_abs(r.Denom_0, DenomFmt_c, DenomAbsFmt_c);
        if NumFmt_c.S = 0 then
            NumSign_v := '0';
        else
            NumSign_v := r.Num_0(r.Num_0'left);
        end if;
        if DenomFmt_c.S = 0 then
            DenomSign_v := '0';
        else
            DenomSign_v := r.Denom_0(r.Denom_0'left);
        end if;
        v.OutNeg(1) := NumSign_v xor DenomSign_v;

        -- *** Stage 2 (Initialization) ***
        v.DenomComp(2) := cl_fix_shift(r.DenomAbs_1, DenomAbsFmt_c, FirstShift_c, DenomCompFmt_c);
        v.NumComp(2)   := cl_fix_resize(r.NumAbs_1, NumAbsFmt_c, NumCompFmt_c);
        v.ResultInt(2) := (others => '0');

        -- *** Stages 3-N (Calculation) ***
        -- Default Value to avoid latches
        NumIn_DenomFmt_v := (others => '0');

        -- Iterations
        for stg in 3 to 2+Iterations_c loop
            v.ResultInt(stg) := r.ResultInt(stg-1)(r.ResultInt(stg-1)'high-1 downto 0) & '0'; -- shift left
            NextNumComp_v    := r.NumComp(stg-1);
            NumIn_DenomFmt_v := cl_fix_resize(r.NumComp(stg-1), NumCompFmt_c, DenomCompFmt_c, Trunc_s, None_s);
            if unsigned(r.DenomComp(stg-1)) <= unsigned(NumIn_DenomFmt_v) then
                v.ResultInt(stg)(0) := '1';
                NextNumComp_v       := cl_fix_sub(r.NumComp(stg-1), NumCompFmt_c, r.DenomComp(stg-1), DenomCompFmt_c, NumCompFmt_c);
            end if;
            v.NumComp(stg) := cl_fix_shift(NextNumComp_v, NumCompFmt_c, 1, NumCompFmt_c, Trunc_s, Sat_s);
        end loop;

        -- *** Stage N+1 (Output) ***
        ResultUnsigned_v := r.ResultInt(2+Iterations_c);
        if r.OutNeg(2+Iterations_c) = '1' then
            v.Out_Quot_N := cl_fix_neg(ResultUnsigned_v, ResultIntFmt_c, OutFmt_c, Round_c, Saturate_c);
        else
            v.Out_Quot_N := cl_fix_resize(ResultUnsigned_v, ResultIntFmt_c, OutFmt_c, Round_c, Saturate_c);
        end if;

        -- *** Assign to signal ***
        r_next <= v;

    end process;

    -- *** Outputs ***
    Out_Valid <= r.Valid(r.Valid'high);
    Out_Quot  <= r.Out_Quot_N;

    -- *** Sequential Proccess ***
    p_seq : process (Clk) is
    begin
        if rising_edge(Clk) then
            r <= r_next;
            if Rst = '1' then
                r.Valid <= (others => '0');
            end if;
        end if;
    end process;

end architecture;
