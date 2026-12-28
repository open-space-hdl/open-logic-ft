<img src="../Logo.png" alt="Logo" width="400">

# osh_base_pkg_string

[Back to **Entity List**](../EntityList.md)

## Source Code

VHDL Source: [osh_base_pkg_string](../../src/base/vhdl/osh_base_pkg_string.vhd)

## Description

This package contains useful string-related functions.

## Definitions

None

## Functions

### Case Conversion

Convert a string to upper or lower case.

```vhdl
function toUpper (a : in string) return string;
function toLower (a : in string) return string;
```

### Case Insensitive Comparison

Compare two strings case insensitive. Leading and trailing whitespaces are ignored (both strings are trimmed before
comparison).

```vhdl
function compareNoCase (
    a : in string;
    b : in string) return boolean;
```

### Trim Whitespaces

Trip white-spaces at the beginning and the end of a string.

```vhdl
function trim (a : in string) return string;
```

### Parse Hex-String to std_logic_vector

Parse a hex-string to std_logic_vector.

```vhdl
function hex2StdLogicVector (
    a         : in string;
    bits      : in natural;
    hasPrefix : in boolean := false) return std_logic_vector;
```

_a_ is the string to parse, _bits_ the width of the resulting vector.

_hasPrefix_ defines whether the string has a _0x_ prefix (e.g. "0xABCD") or not (e.g. "ABCD").

### Count Character Occurrences

Count how often a character occurs in a string.

```vhdl
function countOccurence (
    a : in string;
    c : in character) return natural;
```

### Error Message

Format a standardized error message string from an entity name and a message. The result has the format
`"<name> - <message>"`.

```vhdl
function errorMessage(
    name    : in string;
    message : in string
) return string;
```
