---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Types and functions shared by all modules with selectable TMR.
--
-- TMR modes (generic Tmr_g of the core entities):
--   TmrNone_c         no redundancy
--   TmrLocal_c        LTMR: registers triplicated, logic, voters and ports single
--   TmrDistributed_c  DTMR: registers, logic, voters and ports triplicated, clocks shared
--
-- The length of the mode is the number of copies of logic, voters and ports. Ports and loops of a
-- core can therefore use Tmr_g'range.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_string.all;

---------------------------------------------------------------------------------------------------
-- Package Header
---------------------------------------------------------------------------------------------------
package osh_base_pkg_tmr is

    -- One element per copy
    type tmr_sl_t is array (natural range <>) of std_logic;
    type tmr_slv_t is array (natural range <>) of std_logic_vector;

    type tmr_kind_t is (None, Local, Distributed);
    type tmr_mode_t is array (natural range <>) of tmr_kind_t;

    constant TmrNone_c        : tmr_mode_t(0 to 0) := (others => None);
    constant TmrLocal_c       : tmr_mode_t(0 to 0) := (others => Local);
    constant TmrDistributed_c : tmr_mode_t(0 to 2) := (others => Distributed);

    -- True for the three modes above only
    function tmrModeValid (Mode : tmr_mode_t) return boolean;

    -- "NONE", "LOCAL" or "DISTRIBUTED" (not case sensitive) to mode, for wrappers with a string
    -- generic. Any other string returns TmrNone_c: the wrapper must check the string.
    function toTmrMode (Mode : string) return tmr_mode_t;

    -- Number of copies of the registers: 1 without TMR, otherwise 3
    function tmrRegCopies (Mode : tmr_mode_t) return positive;

    -- Number of copies of the memories: 3 only for TmrDistributed_c with RamTmr
    function tmrRamCopies (
        Mode   : tmr_mode_t;
        RamTmr : boolean) return positive;

    -- Bitwise majority of three copies. A single copy is passed through.
    function tmrVote (Copies : tmr_sl_t) return std_logic;
    function tmrVote (Copies : tmr_slv_t) return std_logic_vector;

    -- Same for logic that exists once per copy. The voter of each copy needs its own Bypass from
    -- osh_base_private_tmr_bypass, otherwise synthesis merges the voters of the copies.
    function tmrVote (
        Copies : tmr_sl_t;
        Bypass : std_logic) return std_logic;
    function tmrVote (
        Copies : tmr_slv_t;
        Bypass : std_logic) return std_logic_vector;

    -- Bitwise majority of three values. The result has the index range of a.
    function tmrVote (a, b, c : std_logic) return std_logic;
    function tmrVote (a, b, c : std_logic_vector) return std_logic_vector;
    function tmrVote (a, b, c : unsigned) return unsigned;
    function tmrVote (a, b, c : signed) return signed;
    function tmrVote (a, b, c : boolean) return boolean;

    -- Bitwise on the two's complement representation. With at most one wrong copy, the result is the
    -- value of the other two. Three different values can give a value outside of the subtype.
    function tmrVote (a, b, c : integer) return integer;

end package;

---------------------------------------------------------------------------------------------------
-- Package Body
---------------------------------------------------------------------------------------------------
package body osh_base_pkg_tmr is

    function tmrModeValid (Mode : tmr_mode_t) return boolean is
    begin
        return Mode'low = 0 and Mode'ascending and
               (Mode = TmrNone_c or Mode = TmrLocal_c or Mode = TmrDistributed_c);
    end function;

    function toTmrMode (Mode : string) return tmr_mode_t is
    begin
        if compareNoCase(Mode, "LOCAL") then
            return TmrLocal_c;
        elsif compareNoCase(Mode, "DISTRIBUTED") then
            return TmrDistributed_c;
        end if;
        return TmrNone_c;
    end function;

    function tmrRegCopies (Mode : tmr_mode_t) return positive is
    begin
        if Mode = TmrNone_c then
            return 1;
        end if;
        return 3;
    end function;

    function tmrRamCopies (
        Mode   : tmr_mode_t;
        RamTmr : boolean) return positive is
    begin
        if RamTmr then
            return Mode'length;
        end if;
        return 1;
    end function;

    function tmrVote (Copies : tmr_sl_t) return std_logic is
        constant L_c : natural := Copies'low;
    begin
        if Copies'length = 1 then
            return Copies(L_c);
        end if;
        return tmrVote(Copies(L_c), Copies(L_c + 1), Copies(L_c + 2));
    end function;

    function tmrVote (Copies : tmr_slv_t) return std_logic_vector is
        constant L_c : natural := Copies'low;
    begin
        if Copies'length = 1 then
            return Copies(L_c);
        end if;
        return tmrVote(Copies(L_c), Copies(L_c + 1), Copies(L_c + 2));
    end function;

    function tmrVote (
        Copies : tmr_sl_t;
        Bypass : std_logic) return std_logic is
        constant L_c : natural := Copies'low;
    begin
        if Copies'length = 1 or Bypass = '1' then
            return Copies(L_c);
        end if;
        return tmrVote(Copies(L_c), Copies(L_c + 1), Copies(L_c + 2));
    end function;

    function tmrVote (
        Copies : tmr_slv_t;
        Bypass : std_logic) return std_logic_vector is
        constant L_c : natural := Copies'low;
    begin
        if Copies'length = 1 or Bypass = '1' then
            return Copies(L_c);
        end if;
        return tmrVote(Copies(L_c), Copies(L_c + 1), Copies(L_c + 2));
    end function;

    function tmrVote (a, b, c : std_logic) return std_logic is
    begin
        return (a and b) or (a and c) or (b and c);
    end function;

    function tmrVote (a, b, c : std_logic_vector) return std_logic_vector is
        variable Result_v : std_logic_vector(a'range);
    begin
        Result_v := (a and b) or (a and c) or (b and c);
        return Result_v;
    end function;

    function tmrVote (a, b, c : unsigned) return unsigned is
        variable Result_v : unsigned(a'range);
    begin
        Result_v := (a and b) or (a and c) or (b and c);
        return Result_v;
    end function;

    function tmrVote (a, b, c : signed) return signed is
        variable Result_v : signed(a'range);
    begin
        Result_v := (a and b) or (a and c) or (b and c);
        return Result_v;
    end function;

    function tmrVote (a, b, c : boolean) return boolean is
    begin
        return (a and b) or (a and c) or (b and c);
    end function;

    function tmrVote (a, b, c : integer) return integer is
        constant Bits_c : positive := 32;
    begin
        return to_integer(tmrVote(to_signed(a, Bits_c), to_signed(b, Bits_c), to_signed(c, Bits_c)));
    end function;

end package body;
