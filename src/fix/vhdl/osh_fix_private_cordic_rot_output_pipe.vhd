---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2025-2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Quadrant correction and output format conversion of the CORDIC rotation.
--
-- Pipeline without protection, derived from olo_fix_cordic_rot of Open Logic.
-- osh_fix_private_cordic_rot_output_core contains one pipeline per copy of the registers and votes the outputs.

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
entity osh_fix_private_cordic_rot_output_pipe is
    generic (
        IntXyFmt_g : string;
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
        In_X      : in    std_logic_vector(fixFmtWidthFromString(IntXyFmt_g) - 1 downto 0);
        In_Y      : in    std_logic_vector(fixFmtWidthFromString(IntXyFmt_g) - 1 downto 0);
        In_Quad   : in    std_logic_vector(1 downto 0);
        -- Output
        Out_Valid : out   std_logic;
        Out_I     : out   std_logic_vector(fixFmtWidthFromString(OutFmt_g) - 1 downto 0);
        Out_Q     : out   std_logic_vector(fixFmtWidthFromString(OutFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_cordic_rot_output_pipe is

    -- Formats
    constant IntXyFmt_c : FixFormat_t   := cl_fix_format_from_string(IntXyFmt_g);
    constant OutFmt_c   : FixFormat_t   := cl_fix_format_from_string(OutFmt_g);
    constant Round_c    : FixRound_t    := cl_fix_round_from_string(Round_g);
    constant Saturate_c : FixSaturate_t := cl_fix_saturate_from_string(Saturate_g);

    -- Quadrant correction
    signal XQc   : std_logic_vector(cl_fix_width(IntXyFmt_c)-1 downto 0);
    signal YQc   : std_logic_vector(cl_fix_width(IntXyFmt_c)-1 downto 0);
    signal QcVld : std_logic;

begin

    p_quadrant : process (Clk) is
    begin
        if rising_edge(Clk) then
            QcVld <= In_Valid;
            if (In_Quad = "00") or (In_Quad = "11") then
                YQc <= In_Y;
                XQc <= In_X;
            else
                YQc <= cl_fix_neg(In_Y, IntXyFmt_c, IntXyFmt_c, Trunc_s, None_s);
                XQc <= cl_fix_neg(In_X, IntXyFmt_c, IntXyFmt_c, Trunc_s, None_s);
            end if;

            -- Reset
            if Rst = '1' then
                QcVld <= '0';
            end if;
        end if;
    end process;

    i_resize_i : entity work.osh_fix_resize_pipe
        generic map (
            AFmt_g      => to_string(IntXyFmt_c),
            ResultFmt_g => to_string(OutFmt_c),
            Round_g     => to_string(Round_c),
            Saturate_g  => to_string(Saturate_c),
            RoundReg_g  => choose(Round_c = Trunc_s, "NO", "YES"),
            SatReg_g    => choose(Saturate_c = None_s, "NO", "YES")
        )
        port map (
            Clk         => Clk,
            Rst         => Rst,
            In_Valid    => QcVld,
            In_A        => XQc,
            Out_Valid   => Out_Valid,
            Out_Result  => Out_I
        );

    i_resize_q : entity work.osh_fix_resize_pipe
        generic map (
            AFmt_g      => to_string(IntXyFmt_c),
            ResultFmt_g => to_string(OutFmt_c),
            Round_g     => to_string(Round_c),
            Saturate_g  => to_string(Saturate_c),
            RoundReg_g  => choose(Round_c = Trunc_s, "NO", "YES"),
            SatReg_g    => choose(Saturate_c = None_s, "NO", "YES")
        )
        port map (
            Clk         => Clk,
            Rst         => Rst,
            In_Valid    => QcVld,
            In_A        => YQc,
            Out_Result  => Out_Q
        );

end architecture;
