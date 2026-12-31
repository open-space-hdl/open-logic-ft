---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2025-2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a rotating CORDIC algorithm in either pipelined or serial mode.
--
-- Documentation: doc/fix/osh_fix_cordic_rot.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_cordic_rot of Open Logic.
-- Wrappers:
--   osh_fix_cordic_rot               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_cordic_rot_dtmr          ports with suffix _0/_1/_2, distributed TMR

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
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_cordic_rot_core is
    generic (
        InMagFmt_g        : string;
        InAngFmt_g        : string;
        OutFmt_g          : string;
        IntXyFmt_g        : string                 := "AUTO";
        IntAngFmt_g       : string                 := "AUTO";
        Iterations_g      : positive range 3 to 32 := 16;
        Mode_g            : string                 := "PIPELINED";
        GainCorrCoefFmt_g : string                 := "(0,0,17)";
        Round_g           : string                 := FixRound_Trunc_c;
        Saturate_g        : string                 := FixSaturate_Warn_c;
        Tmr_g             : tmr_mode_t             := TmrNone_c
    );
    port (
        -- Control Signals
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Mag    : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InMagFmt_g)-1 downto 0);
        In_Ang    : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(InAngFmt_g)-1 downto 0);
        -- Output
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_I     : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g)-1 downto 0);
        Out_Q     : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g)-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_cordic_rot_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Formats
    constant EntityName_c : string      := "osh_fix_cordic_rot";
    constant InMagFmt_c   : FixFormat_t := cl_fix_format_from_string(InMagFmt_g);
    constant InAngFmt_c   : FixFormat_t := cl_fix_format_from_string(InAngFmt_g);
    constant OutFmt_c     : FixFormat_t := cl_fix_format_from_string(OutFmt_g);
    constant IntXyFmt_c   : FixFormat_t := choose(compareNoCase(IntXyFmt_g, "AUTO"),
                                                  (1, InMagFmt_c.I + 1, OutFmt_c.F + 3),
                                                  fixFmtFromStringTolerant(IntXyFmt_g));
    constant IntAngFmt_c  : FixFormat_t := choose(compareNoCase(IntAngFmt_g, "AUTO"),
                                                  (1, -2, InAngFmt_c.F + 3),
                                                  fixFmtFromStringTolerant(IntAngFmt_g));

    -- Constants
    constant AngleTableReal_c : RealArray_t(0 to 31) := (0.125,                 0.0737918088252,    0.0389895651887,    0.0197917120803,
                                                         0.00993426215277,    0.00497197391179,    0.00248659363948,    0.00124337269683,
                                                         0.000621695834357,    0.000310849102962,    0.000155424699705,    7.77123683806e-05,
                                                         3.88561865063e-05,    1.94280935426e-05,    9.71404680751e-06,    4.85702340828e-06,
                                                         2.4285117047e-06,    1.21425585242e-06,    6.0712792622e-07,    3.03563963111e-07,
                                                         1.51781981556e-07,    7.58909907779e-08,    3.7945495389e-08,    1.89727476945e-08,
                                                         9.48637384724e-09,    4.74318692362e-09,    2.37159346181e-09,    1.1857967309e-09,
                                                         5.92898365452e-10,    2.96449182726e-10,    1.48224591363e-10,    7.41122956816e-11);

    constant QuadFmt_c : FixFormat_t := (0, 0, 2);

    type AngleTable_t is array (0 to Iterations_g-1) of std_logic_vector(cl_fix_width(IntAngFmt_c)-1 downto 0);

    function angleTableStdlv return AngleTable_t is
        variable Table_v : AngleTable_t;
    begin

        for i in 0 to Iterations_g-1 loop
            Table_v(i) := cl_fix_from_real(AngleTableReal_c(i), IntAngFmt_c);
        end loop;

        return Table_v;
    end function;

    constant AngleTable_c : AngleTable_t := angleTableStdlv;

    -- *** Functions ***
    -- Cordic step for X
    function cordicStepx (
        xLast        : std_logic_vector;
        yLast        : std_logic_vector;
        zLast        : std_logic_vector;
        shift        : integer) return std_logic_vector is
        -- Declarations
        constant YShifted_c : std_logic_vector := fixDynShift(yLast, IntXyFmt_c, -shift, -Iterations_g, 0, IntXyFmt_c, Trunc_s, None_s);
    begin

        if signed(zLast) > 0 then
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
        xLast        : std_logic_vector;
        yLast        : std_logic_vector;
        zLast        : std_logic_vector;
        shift        : integer) return std_logic_vector is
        -- Declarations
        constant XShifted_c : std_logic_vector := fixDynShift(xLast, IntXyFmt_c, -shift, -Iterations_g, 0, IntXyFmt_c, Trunc_s, None_s);
    begin

        if signed(zLast) > 0 then
            return    cl_fix_add(yLast, IntXyFmt_c,
                                XShifted_c, IntXyFmt_c,
                                IntXyFmt_c, Trunc_s, None_s);
        else
            return    cl_fix_sub(yLast, IntXyFmt_c,
                                XShifted_c, IntXyFmt_c,
                                IntXyFmt_c, Trunc_s, None_s);
        end if;
    end function;

    -- Cordic step for Z
    function cordicStepz (
        zLast        : std_logic_vector;
        iteration    : integer) return std_logic_vector is
        -- Declarations
        constant Atan_c : std_logic_vector(cl_fix_width(IntAngFmt_c)-1 downto 0) := AngleTable_c(iteration);
    begin
        if signed(zLast) > 0 then
            return    cl_fix_sub(zLast, IntAngFmt_c,
                                Atan_c, IntAngFmt_c,
                                IntAngFmt_c, Trunc_s, None_s);
        else
            return    cl_fix_add(zLast, IntAngFmt_c,
                                Atan_c, IntAngFmt_c,
                                IntAngFmt_c, Trunc_s, None_s);
        end if;
    end function;

    -- Registers that drive an instance
    signal CordVld : tmr_sl_t(Tmr_g'range);
    signal X       : tmr_slv_t(Tmr_g'range)(cl_fix_width(IntXyFmt_c)-1 downto 0);
    signal Y       : tmr_slv_t(Tmr_g'range)(cl_fix_width(IntXyFmt_c)-1 downto 0);
    signal Quad    : tmr_slv_t(Tmr_g'range)(1 downto 0);

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_fix_cordic_rot_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert InMagFmt_c.S = 0
        report errorMessage(EntityName_c, "InMagFmt_g must be unsigned")
        severity error;

    assert InAngFmt_c.S = 0
        report errorMessage(EntityName_c, "InAngFmt_g must be (0,0,x))")
        severity error;

    assert InAngFmt_c.I = 0
        report errorMessage(EntityName_c, "InAngFmt_g must be (0,0,x))")
        severity error;

    assert IntXyFmt_c.S = 1
        report errorMessage(EntityName_c, "IntXyFmt_g must be signed")
        severity error;

    assert IntAngFmt_c.S = 1
        report errorMessage(EntityName_c, "IntAngFmt_g must be sig(1,-2,x)ned")
        severity error;

    assert IntAngFmt_c.I = -2
        report errorMessage(EntityName_c, "IntAngFmt_g must be (1,-2,x)")
        severity error;

    assert compareNoCase(Mode_g, "PIPELINED") or compareNoCase(Mode_g, "SERIAL")
        report errorMessage(EntityName_c, "Mode_g must be PIPELINED or SERIAL")
        severity error;

    -- *** Pipelined Implementation ***
    g_pipelined : if compareNoCase(Mode_g, "PIPELINED") generate

        g_copy : for copy in Tmr_g'range generate

            In_Ready(copy) <= '1';

        end generate;

        i_pipe : entity work.osh_fix_private_cordic_rot_core
            generic map (
                InMagFmt_g        => InMagFmt_g,
                InAngFmt_g        => InAngFmt_g,
                OutFmt_g          => OutFmt_g,
                IntXyFmt_g        => to_string(IntXyFmt_c),
                IntAngFmt_g       => to_string(IntAngFmt_c),
                Iterations_g      => Iterations_g,
                GainCorrCoefFmt_g => GainCorrCoefFmt_g,
                Round_g           => Round_g,
                Saturate_g        => Saturate_g,
                Tmr_g             => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => In_Valid,
                In_Mag    => In_Mag,
                In_Ang    => In_Ang,
                Out_Valid => Out_Valid,
                Out_I     => Out_I,
                Out_Q     => Out_Q
            );

    end generate;

    -- *** Serial Implementation ***
    g_serial : if compareNoCase(Mode_g, "SERIAL") generate
        -- *** Two Process Method ***
        type TwoProcess_r is record
            InReady    : std_logic;
            InReadyCnt : integer range 0 to Iterations_g-1;
            XinValid   : std_logic;
            Xin        : std_logic_vector(cl_fix_width(IntXyFmt_c)-1 downto 0);
            Yin        : std_logic_vector(cl_fix_width(IntXyFmt_c)-1 downto 0);
            Zin        : std_logic_vector(cl_fix_width(IntAngFmt_c)-1 downto 0);
            QuadIn     : std_logic_vector(1 downto 0);
            CordVld    : std_logic;
            IterCnt    : integer range 0 to Iterations_g-1;
            Quad       : std_logic_vector(1 downto 0);
            X          : std_logic_vector(cl_fix_width(IntXyFmt_c)-1 downto 0);
            Y          : std_logic_vector(cl_fix_width(IntXyFmt_c)-1 downto 0);
            Z          : std_logic_vector(cl_fix_width(IntAngFmt_c)-1 downto 0);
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
                InReady    => tmrVote(Regs(0).InReady, Regs(1).InReady, Regs(2).InReady),
                InReadyCnt => tmrVote(Regs(0).InReadyCnt, Regs(1).InReadyCnt, Regs(2).InReadyCnt),
                XinValid   => tmrVote(Regs(0).XinValid, Regs(1).XinValid, Regs(2).XinValid),
                Xin        => tmrVote(Regs(0).Xin, Regs(1).Xin, Regs(2).Xin),
                Yin        => tmrVote(Regs(0).Yin, Regs(1).Yin, Regs(2).Yin),
                Zin        => tmrVote(Regs(0).Zin, Regs(1).Zin, Regs(2).Zin),
                QuadIn     => tmrVote(Regs(0).QuadIn, Regs(1).QuadIn, Regs(2).QuadIn),
                CordVld    => tmrVote(Regs(0).CordVld, Regs(1).CordVld, Regs(2).CordVld),
                IterCnt    => tmrVote(Regs(0).IterCnt, Regs(1).IterCnt, Regs(2).IterCnt),
                Quad       => tmrVote(Regs(0).Quad, Regs(1).Quad, Regs(2).Quad),
                X          => tmrVote(Regs(0).X, Regs(1).X, Regs(2).X),
                Y          => tmrVote(Regs(0).Y, Regs(1).Y, Regs(2).Y),
                Z          => tmrVote(Regs(0).Z, Regs(1).Z, Regs(2).Z)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1);
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        signal InBeat    : tmr_sl_t(Tmr_g'range);
        signal ProcMag   : tmr_slv_t(Tmr_g'range)(cl_fix_width(IntXyFmt_c)-1 downto 0);
        signal ProcAng   : tmr_slv_t(Tmr_g'range)(cl_fix_width(InAngFmt_c)-1 downto 0);
        signal ProcValid : tmr_sl_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            -- *** Combinatorial Process ***
            p_comb : process (all) is
                variable c, v : TwoProcess_r;
            begin
                c := r_vote(copy);
                v := c;

                -- *** Input Handshake ***
                -- Ready is asserted early to compensate for the latency of the input registers
                if c.InReady = '1' and In_Valid(copy) = '1' then
                    v.InReady    := '0';
                    v.InReadyCnt := 0;
                end if;
                if c.InReady = '0' then
                    v.InReadyCnt := c.InReadyCnt + 1;
                    if c.InReadyCnt = Iterations_g - 2 then
                        v.InReady := '1';
                    end if;
                end if;

                -- *** Input Latching ***
                if c.XinValid = '0' and ProcValid(copy) = '1' then
                    v.XinValid := '1';
                    v.Xin      := ProcMag(copy);
                    v.Yin      := (others => '0');
                    v.Zin      := cl_fix_resize(ProcAng(copy), InAngFmt_c, IntAngFmt_c, Trunc_s, None_s);
                    v.QuadIn   := cl_fix_resize(ProcAng(copy), InAngFmt_c, QuadFmt_c, Trunc_s, None_s);
                end if;

                -- *** CORDIC Iterations ***
                v.CordVld := '0';
                if c.IterCnt = 0 then
                    -- Start with the first iteration
                    if c.XinValid = '1' then
                        v.X        := cordicStepx(c.Xin, c.Yin, c.Zin, 0);
                        v.Y        := cordicStepy(c.Xin, c.Yin, c.Zin, 0);
                        v.Z        := cordicStepz(c.Zin, 0);
                        v.Quad     := c.QuadIn;
                        v.IterCnt  := c.IterCnt + 1;
                        v.XinValid := '0';
                    end if;
                else
                    -- Further iterations
                    v.X := cordicStepx(c.X, c.Y, c.Z, c.IterCnt);
                    v.Y := cordicStepy(c.X, c.Y, c.Z, c.IterCnt);
                    v.Z := cordicStepz(c.Z, c.IterCnt);
                    if c.IterCnt = Iterations_g-1 then
                        v.IterCnt := 0;
                        v.CordVld := '1';
                    else
                        v.IterCnt := c.IterCnt + 1;
                    end if;
                end if;

                r_next(copy) <= v;
            end process;

            In_Ready(copy) <= r_vote(copy).InReady;
            InBeat(copy)   <= r_vote(copy).InReady and In_Valid(copy);

            CordVld(copy) <= r_vote(copy).CordVld;
            X(copy)       <= r_vote(copy).X;
            Y(copy)       <= r_vote(copy).Y;
            Quad(copy)    <= r_vote(copy).Quad;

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
                        r(i).InReady  <= '1';
                        r(i).XinValid <= '0';
                        r(i).CordVld  <= '0';
                        r(i).IterCnt  <= 0;
                    end if;
                end if;
            end process;

        end generate;

        i_input : entity work.osh_fix_private_cordic_rot_input_core
            generic map (
                InMagFmt_g        => InMagFmt_g,
                InAngFmt_g        => InAngFmt_g,
                IntXyFmt_g        => to_string(IntXyFmt_c),
                Iterations_g      => Iterations_g,
                GainCorrCoefFmt_g => GainCorrCoefFmt_g,
                Tmr_g             => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => InBeat,
                In_Mag    => In_Mag,
                In_Ang    => In_Ang,
                Out_Valid => ProcValid,
                Out_Mag   => ProcMag,
                Out_Ang   => ProcAng
            );

        i_output : entity work.osh_fix_private_cordic_rot_output_core
            generic map (
                IntXyFmt_g => to_string(IntXyFmt_c),
                OutFmt_g   => OutFmt_g,
                Round_g    => Round_g,
                Saturate_g => Saturate_g,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => CordVld,
                In_X      => X,
                In_Y      => Y,
                In_Quad   => Quad,
                Out_Valid => Out_Valid,
                Out_I     => Out_I,
                Out_Q     => Out_Q
            );

    end generate;

end architecture;
