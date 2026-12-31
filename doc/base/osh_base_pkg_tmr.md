<img src="../Logo.png" alt="Logo" width="400">

# osh_base_pkg_tmr

[Back to **Entity List**](../EntityList.md)

## Source Code

VHDL Source: [osh_base_pkg_tmr](../../src/base/vhdl/osh_base_pkg_tmr.vhd)

## Description

This package contains the types and functions of all modules with selectable triple modular redundancy (TMR). The TMR
modes are described in [Selectable TMR](../Tmr.md).

## Types and Constants

| Name               | Description                                                                              |
| :----------------- | :--------------------------------------------------------------------------------------- |
| tmr_sl_t           | Array of _std_logic_, one element per copy                                               |
| tmr_slv_t          | Array of _std_logic_vector_, one element per copy                                        |
| tmr_mode_t         | Type of the generic _Tmr_g_ of the cores. Its length is the number of copies of the logic, so ports and loops can use _Tmr_g'range_. |
| TmrNone_c          | No redundancy                                                                            |
| TmrLocal_c         | Local TMR                                                                                |
| TmrDistributed_c   | Distributed TMR                                                                          |

## Functions

### tmrVote()

Bitwise majority of three copies: every bit takes the value that at least two copies have. A copy that differs from the
other two, in any number of bits, is therefore outvoted.

```vhdl
function tmrVote (Copies : tmr_sl_t) return std_logic;
function tmrVote (Copies : tmr_slv_t) return std_logic_vector;
function tmrVote (Copies : tmr_sl_t; Bypass : std_logic) return std_logic;
function tmrVote (Copies : tmr_slv_t; Bypass : std_logic) return std_logic_vector;
function tmrVote (a, b, c : std_logic) return std_logic;
function tmrVote (a, b, c : std_logic_vector) return std_logic_vector;
function tmrVote (a, b, c : unsigned) return unsigned;
function tmrVote (a, b, c : signed) return signed;
function tmrVote (a, b, c : boolean) return boolean;
function tmrVote (a, b, c : integer) return integer;
```

- The array variants pass a single copy through, so they can be used without TMR as well.
- The variants with _Bypass_ are for logic that exists once per copy. They return the first copy if _Bypass_ is '1'. The
  signal is always '0' and keeps synthesis from merging the voters of the copies, see
  [Selectable TMR](../Tmr.md#implementation).
- The vector variants return a value with the index range of _a_. All three arguments must have the same length.
- The _integer_ variant votes bitwise on the 32-bit two's complement representation. A register of an integer
  subtype keeps only the bits of its range after synthesis. If at most one copy differs from the other two (a single
  upset), the result is the value of the two equal copies; three different values can give a value outside the
  subtype of the register.

Enumeration types are not covered by the package. A module with an enumeration in a register (for example the state of
a state machine) votes on the position of the value:

```vhdl
function tmrVote (a, b, c : Fsm_t) return Fsm_t is
begin
    return Fsm_t'val(tmrVote(Fsm_t'pos(a), Fsm_t'pos(b), Fsm_t'pos(c)));
end function;
```

Do not compare whole values instead (`if a = b ...`): this needs more logic than one voter per bit.

### tmrRegCopies()

Number of copies of the registers: 1 without TMR, otherwise 3.

```vhdl
function tmrRegCopies (Mode : tmr_mode_t) return positive;
```

### tmrRamCopies()

Number of copies of the memories: 3 only for _TmrDistributed_c_ with _RamTmr_ = true.

```vhdl
function tmrRamCopies (Mode : tmr_mode_t; RamTmr : boolean) return positive;
```

### tmrModeValid()

True for the three constants _TmrNone_c_, _TmrLocal_c_ and _TmrDistributed_c_ only. Every core checks its generic
_Tmr_g_ with this function.

```vhdl
function tmrModeValid (Mode : tmr_mode_t) return boolean;
```

### toTmrMode()

Converts "NONE", "LOCAL" or "DISTRIBUTED" (not case-sensitive) to a mode. Any other string returns _TmrNone_c_.

```vhdl
function toTmrMode (Mode : string) return tmr_mode_t;
```
