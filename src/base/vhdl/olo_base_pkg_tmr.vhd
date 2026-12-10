---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Package containing the majority voters of the local triple modular redundancy (TMR) of
-- registers (generic Tmr_g). Every function returns the bitwise majority of three copies of a
-- value, so a value that differs from the other two in any number of bits is outvoted.
--
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_pkg_tmr.md
--
-- Note: The link points to the documentation of the latest release. If you
--       use an older version, the documentation might not match the code.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

---------------------------------------------------------------------------------------------------
-- Package Header
---------------------------------------------------------------------------------------------------
package olo_base_pkg_tmr is

    function majority (a, b, c : in std_logic) return std_logic;

    -- The result has the index range of a
    function majority (a, b, c : in std_logic_vector) return std_logic_vector;

    function majority (a, b, c : in unsigned) return unsigned;

    function majority (a, b, c : in signed) return signed;

    function majority (a, b, c : in boolean) return boolean;

    -- Bitwise on the 32-bit two's complement representation. A register of an integer subtype keeps
    -- only the bits of its range after synthesis. If at most one copy differs from the other two (a
    -- single upset), the result is the value of the two equal copies; three different values can give
    -- a value outside the subtype of the register.
    function majority (a, b, c : in integer) return integer;

end package;

---------------------------------------------------------------------------------------------------
-- Package Body
---------------------------------------------------------------------------------------------------
package body olo_base_pkg_tmr is

    function majority (a, b, c : in std_logic) return std_logic is
    begin
        return (a and b) or (a and c) or (b and c);
    end function;

    function majority (a, b, c : in std_logic_vector) return std_logic_vector is
        variable Result_v : std_logic_vector(a'range);
    begin
        Result_v := (a and b) or (a and c) or (b and c);
        return Result_v;
    end function;

    function majority (a, b, c : in unsigned) return unsigned is
        variable Result_v : unsigned(a'range);
    begin
        Result_v := (a and b) or (a and c) or (b and c);
        return Result_v;
    end function;

    function majority (a, b, c : in signed) return signed is
        variable Result_v : signed(a'range);
    begin
        Result_v := (a and b) or (a and c) or (b and c);
        return Result_v;
    end function;

    function majority (a, b, c : in boolean) return boolean is
    begin
        return (a and b) or (a and c) or (b and c);
    end function;

    function majority (a, b, c : in integer) return integer is
        constant Bits_c : positive := 32;
        variable A_v    : signed(Bits_c - 1 downto 0);
        variable B_v    : signed(Bits_c - 1 downto 0);
        variable C_v    : signed(Bits_c - 1 downto 0);
    begin
        A_v := to_signed(a, Bits_c);
        B_v := to_signed(b, Bits_c);
        C_v := to_signed(c, Bits_c);
        return to_integer((A_v and B_v) or (A_v and C_v) or (B_v and C_v));
    end function;

end package body;
