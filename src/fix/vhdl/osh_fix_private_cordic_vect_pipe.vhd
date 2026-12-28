---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2025-2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Pipelined CORDIC vectoring.
--
-- Pipeline without protection, derived from olo_fix_cordic_vect of Open Logic.
-- osh_fix_private_cordic_vect_core contains one pipeline per copy of the registers and votes the outputs.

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
    use work.osh_base_pkg_array.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_private_cordic_vect_pipe is
    generic (
        InFmt_g           : string;
        OutMagFmt_g       : string;
        OutAngFmt_g       : string;
        IntXyFmt_g        : string;
        IntAngFmt_g       : string;
        Iterations_g      : positive range 3 to 32;
        GainCorrCoefFmt_g : string;
        Round_g           : string;
        Saturate_g        : string
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    std_logic;
        -- Input
        In_Valid  : in    std_logic;
        In_I      : in    std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_Q      : in    std_logic_vector(fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        -- Output
        Out_Valid : out   std_logic;
        Out_Mag   : out   std_logic_vector(fixFmtWidthFromString(OutMagFmt_g) - 1 downto 0);
        Out_Ang   : out   std_logic_vector(fixFmtWidthFromString(OutAngFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_cordic_vect_pipe is

    -- Formats
    constant InFmt_c     : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant OutMagFmt_c : FixFormat_t := cl_fix_format_from_string(OutMagFmt_g);
    constant OutAngFmt_c : FixFormat_t := cl_fix_format_from_string(OutAngFmt_g);
    constant IntXyFmt_c  : FixFormat_t := choose(compareNoCase(IntXyFmt_g, "AUTO"),
                                                 (1, InFmt_c.I + 2, max(OutMagFmt_c.F, OutAngFmt_c.F - InFmt_c.I) + 4),
                                                 fixFmtFromStringTolerant(IntXyFmt_g));
    constant IntAngFmt_c : FixFormat_t := choose(compareNoCase(IntAngFmt_g, "AUTO"),
                                                 (1, -1, OutAngFmt_c.F + 3),
                                                 fixFmtFromStringTolerant(IntAngFmt_g));

    -- For angles in scaled radians, there is no difference between unsigned or signed (two's
    -- compliment). However, AngleTableReal_c has been hard-coded as unsigned, so we force that.
    constant TableFmt_c : FixFormat_t := (0, -2, IntAngFmt_c.F);

    -- Constants
    constant AngleTableReal_c : RealArray_t(0 to 31) := (0.125,              0.0737918088252,    0.0389895651887,    0.0197917120803,
                                                         0.00993426215277,   0.00497197391179,   0.00248659363948,   0.00124337269683,
                                                         0.000621695834357,  0.000310849102962,  0.000155424699705,  7.77123683806e-05,
                                                         3.88561865063e-05,  1.94280935426e-05,  9.71404680751e-06,  4.85702340828e-06,
                                                         2.4285117047e-06,   1.21425585242e-06,  6.0712792622e-07,   3.03563963111e-07,
                                                         1.51781981556e-07,  7.58909907779e-08,  3.7945495389e-08,   1.89727476945e-08,
                                                         9.48637384724e-09,  4.74318692362e-09,  2.37159346181e-09,  1.1857967309e-09,
                                                         5.92898365452e-10,  2.96449182726e-10,  1.48224591363e-10,  7.41122956816e-11);

    type AngleTable_t is array (0 to Iterations_g-1) of std_logic_vector(cl_fix_width(TableFmt_c)-1 downto 0);

    function angleTableStdlv return AngleTable_t is
        variable Table_v : AngleTable_t;
    begin

        for i in 0 to Iterations_g-1 loop
            Table_v(i) := cl_fix_from_real(AngleTableReal_c(i), TableFmt_c);
        end loop;

        return Table_v;
    end function;

    constant AngleTable_c : AngleTable_t := angleTableStdlv;

    -- *** Functions ***
    -- Cordic step for X
    function cordicStepx (
        xLast       : std_logic_vector;
        yLast       : std_logic_vector;
        shift       : integer) return std_logic_vector is
        -- Declarations
        constant YShifted_c : std_logic_vector := fixDynShift(yLast, IntXyFmt_c, -shift, -Iterations_g, 0, IntXyFmt_c, Trunc_s, None_s);
    begin

        if signed(yLast) < 0 then
            return cl_fix_sub(xLast, IntXyFmt_c,
                              YShifted_c, IntXyFmt_c,
                              IntXyFmt_c, Trunc_s, None_s);
        else
            return cl_fix_add(xLast, IntXyFmt_c,
                              YShifted_c, IntXyFmt_c,
                              IntXyFmt_c, Trunc_s, None_s);

        end if;
    end function;

    -- Cordic step for Y
    function cordicStepy (
        xLast       : std_logic_vector;
        yLast       : std_logic_vector;
        shift       : integer) return std_logic_vector is
        -- Declarations
        constant XShifted_c : std_logic_vector := fixDynShift(xLast, IntXyFmt_c, -shift, -Iterations_g, 0, IntXyFmt_c, Trunc_s, None_s);
    begin

        if signed(yLast) < 0 then
            return  cl_fix_add(yLast, IntXyFmt_c,
                               XShifted_c, IntXyFmt_c,
                               IntXyFmt_c, Trunc_s, None_s);
        else
            return  cl_fix_sub(yLast, IntXyFmt_c,
                               XShifted_c, IntXyFmt_c,
                               IntXyFmt_c, Trunc_s, None_s);
        end if;
    end function;

    -- Cordic step for Z
    function cordicStepz (
        zLast       : std_logic_vector;
        yLast       : std_logic_vector;
        iteration   : integer) return std_logic_vector is
        -- Declarations
        constant Atan_c : std_logic_vector(cl_fix_width(TableFmt_c)-1 downto 0) := AngleTable_c(iteration);
    begin
        if signed(yLast) < 0 then
            return  cl_fix_sub(zLast, IntAngFmt_c,
                               Atan_c, TableFmt_c,
                               IntAngFmt_c, Trunc_s, None_s);
        else
            return  cl_fix_add(zLast, IntAngFmt_c,
                               Atan_c, TableFmt_c,
                               IntAngFmt_c, Trunc_s, None_s);
        end if;
    end function;

    -- Types and signals
    type IntArr_t is array (natural range <>) of std_logic_vector(cl_fix_width(IntXyFmt_c)-1 downto 0);
    type AngArr_t is array (natural range <>) of std_logic_vector(cl_fix_width(IntAngFmt_c)-1 downto 0);

    signal IReg   : std_logic_vector(cl_fix_width(InFmt_c)-1 downto 0);
    signal Qreg   : std_logic_vector(cl_fix_width(InFmt_c)-1 downto 0);
    signal VldReg : std_logic;
    signal X, Y   : IntArr_t(0 to Iterations_g);
    signal Z      : AngArr_t(0 to Iterations_g);
    signal Vld    : std_logic_vector(0 to Iterations_g);
    signal Quad   : StlvArray2_t(0 to Iterations_g);

begin

    p_cordic_pipelined : process (Clk) is
    begin
        if rising_edge(Clk) then
            -- Input registering
            VldReg <= In_Valid;
            IReg   <= In_I;
            Qreg   <= In_Q;

            -- Map to quadrant one
            -- No rounding or saturation because IntXyFmt_c is checked to have sufficient int and frac bits
            X(0)    <= cl_fix_abs(IReg, InFmt_c, IntXyFmt_c, Trunc_s, None_s);
            Y(0)    <= cl_fix_abs(Qreg, InFmt_c, IntXyFmt_c, Trunc_s, None_s);
            Z(0)    <= (others => '0');
            Quad(0) <= IReg(IReg'left) & Qreg(Qreg'left);
            Vld(0)  <= VldReg;

            -- Cordic Iterations_g
            Vld(1 to Vld'high)   <= Vld(0 to Vld'high-1);
            Quad(1 to Quad'high) <= Quad(0 to Quad'high-1);

            for i in 0 to Iterations_g-1 loop
                X(i+1) <= cordicStepx(X(i), Y(i), i);
                Y(i+1) <= cordicStepy(X(i), Y(i), i);
                Z(i+1) <= cordicStepz(Z(i), Y(i), i);
            end loop;

            -- Reset
            if Rst = '1' then
                Vld    <= (others => '0');
                VldReg <= '0';
            end if;
        end if;
    end process;

    i_output : entity work.osh_fix_private_cordic_vect_output_pipe
        generic map (
            IntXyFmt_g        => to_string(IntXyFmt_c),
            IntAngFmt_g       => to_string(IntAngFmt_c),
            OutMagFmt_g       => OutMagFmt_g,
            OutAngFmt_g       => OutAngFmt_g,
            Iterations_g      => Iterations_g,
            GainCorrCoefFmt_g => GainCorrCoefFmt_g,
            Round_g           => Round_g,
            Saturate_g        => Saturate_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Valid  => Vld(Iterations_g),
            In_X      => X(Iterations_g),
            In_Z      => Z(Iterations_g),
            In_Quad   => Quad(Iterations_g),
            Out_Valid => Out_Valid,
            Out_Mag   => Out_Mag,
            Out_Ang   => Out_Ang
        );

end architecture;
