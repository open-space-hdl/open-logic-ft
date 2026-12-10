<img src="../Logo.png" alt="Logo" width="400">

# olo_base_pkg_tmr

[Back to **Entity List**](../EntityList.md)

## Status Information

![Endpoint Badge](https://img.shields.io/endpoint?url=https://storage.googleapis.com/open-logic-badges/coverage/olo_base_pkg_tmr.json?cacheSeconds=0)
![Endpoint Badge](https://img.shields.io/endpoint?url=https://storage.googleapis.com/open-logic-badges/branches/olo_base_pkg_tmr.json?cacheSeconds=0)
![Endpoint Badge](https://img.shields.io/endpoint?url=https://storage.googleapis.com/open-logic-badges/issues/olo_base_pkg_tmr.json?cacheSeconds=0)

VHDL Source: [olo_base_pkg_tmr](../../src/base/vhdl/olo_base_pkg_tmr.vhd)

## Description

This package contains the majority voters of the local triple modular redundancy (TMR) of registers, which the
entities with the generic _Tmr_g_ use (see [Reset Style and Local TMR](./reset_and_tmr.md)). Each function returns the
bitwise majority of three copies of a value: every bit takes the value that at least two copies have. A copy that
differs from the other two, in any number of bits, is therefore outvoted.

Entities declare the voter of their register record next to the record, as a function of the same name that applies
_majority()_ to every field.

## Functions

### majority()

Bitwise majority of three values.

```vhdl
function majority (a, b, c : in std_logic) return std_logic;
function majority (a, b, c : in std_logic_vector) return std_logic_vector;
function majority (a, b, c : in unsigned) return unsigned;
function majority (a, b, c : in signed) return signed;
function majority (a, b, c : in boolean) return boolean;
function majority (a, b, c : in integer) return integer;
```

- The vector variants return a value with the index range of _a_. All three arguments must have the same length.
- The _integer_ variant votes bitwise on the 32-bit two's complement representation. A register of an integer
  subtype keeps only the bits of its range after synthesis. If at most one copy differs from the other two (a single
  upset), the result is the value of the two equal copies; three different values can give a value outside the
  subtype of the register.

Enumeration types are not covered by the package. An entity with an enumeration in a register (for example the state
of a state machine) votes on the whole value instead:

```vhdl
function majority (a, b, c : in Fsm_t) return Fsm_t is
begin
    if a = b or a = c then
        return a;
    end if;
    return b;
end function;
```
