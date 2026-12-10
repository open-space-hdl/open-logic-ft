---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

library olo;
    use olo.olo_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity olo_base_pkg_tmr_tb is
    generic (
        runner_cfg     : string
    );
end entity;

architecture sim of olo_base_pkg_tmr_tb is

begin

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 1 ms);

    p_control : process is
        variable Slv_v      : std_logic_vector(7 downto 0);
        variable SlvAsc_v   : std_logic_vector(0 to 3);
        variable Unsigned_v : unsigned(5 downto 0);
        variable Signed_v   : signed(5 downto 0);
        variable Integer_v  : integer;
        variable Expected_v : std_logic;
        variable Ones_v     : natural;
        variable In_v       : std_logic_vector(2 downto 0);
        variable InBool_v   : std_logic_vector(2 downto 0);
        variable BoolA_v    : boolean;
        variable BoolB_v    : boolean;
        variable BoolC_v    : boolean;
    begin
        test_runner_setup(runner, runner_cfg);

        wait for 1 ns;

        while test_suite loop

            -- All eight combinations of three bits
            if run("majority-std_logic") then

                for i in 0 to 7 loop
                    In_v   := std_logic_vector(to_unsigned(i, 3));
                    Ones_v := 0;

                    for b in 0 to 2 loop
                        if In_v(b) = '1' then
                            Ones_v := Ones_v + 1;
                        end if;
                    end loop;

                    if Ones_v >= 2 then
                        Expected_v := '1';
                    else
                        Expected_v := '0';
                    end if;
                    check_equal(majority(In_v(2), In_v(1), In_v(0)), Expected_v, "majority(" & to_string(In_v) & ")");
                end loop;

            -- Every copy outvoted in a different set of bits, index range of the first argument kept
            elsif run("majority-std_logic_vector") then
                Slv_v := majority(x"A5", x"A5", x"A5");
                check_equal(Slv_v, std_logic_vector'(x"A5"), "all equal");
                Slv_v := majority(x"5A", x"A5", x"A5");
                check_equal(Slv_v, std_logic_vector'(x"A5"), "first copy differs in every bit");
                Slv_v := majority(x"A5", x"00", x"A5");
                check_equal(Slv_v, std_logic_vector'(x"A5"), "second copy differs");
                Slv_v := majority(x"A5", x"A5", x"FF");
                check_equal(Slv_v, std_logic_vector'(x"A5"), "third copy differs");
                -- Bits 7..4 outvoted in the first copy, bits 3..0 in the third copy
                Slv_v    := majority(x"0F", x"FF", x"F0");
                check_equal(Slv_v, std_logic_vector'(x"FF"), "different copies outvoted per bit");
                SlvAsc_v := majority(std_logic_vector'("1100"), std_logic_vector'("1010"), std_logic_vector'("1001"));
                check_equal(SlvAsc_v, std_logic_vector'("1000"), "ascending range");
                check_equal(majority(std_logic_vector'("1100"), "1010", "1001")'left, 0, "range of the first argument");

            elsif run("majority-unsigned") then
                Unsigned_v := majority(to_unsigned(37, 6), to_unsigned(37, 6), to_unsigned(37, 6));
                check_equal(Unsigned_v, 37, "all equal");
                Unsigned_v := majority(to_unsigned(0, 6), to_unsigned(37, 6), to_unsigned(37, 6));
                check_equal(Unsigned_v, 37, "first copy differs");
                Unsigned_v := majority(to_unsigned(37, 6), to_unsigned(63, 6), to_unsigned(37, 6));
                check_equal(Unsigned_v, 37, "second copy differs");
                Unsigned_v := majority(to_unsigned(37, 6), to_unsigned(37, 6), to_unsigned(26, 6));
                check_equal(Unsigned_v, 37, "third copy differs");

            elsif run("majority-signed") then
                Signed_v := majority(to_signed(-19, 6), to_signed(-19, 6), to_signed(-19, 6));
                check_equal(Signed_v, -19, "all equal");
                Signed_v := majority(to_signed(18, 6), to_signed(-19, 6), to_signed(-19, 6));
                check_equal(Signed_v, -19, "first copy differs");
                Signed_v := majority(to_signed(-19, 6), to_signed(31, 6), to_signed(-19, 6));
                check_equal(Signed_v, -19, "second copy differs");
                Signed_v := majority(to_signed(-19, 6), to_signed(-19, 6), to_signed(-32, 6));
                check_equal(Signed_v, -19, "third copy differs");

            elsif run("majority-boolean") then

                for i in 0 to 7 loop
                    InBool_v := std_logic_vector(to_unsigned(i, 3));
                    BoolA_v  := InBool_v(2) = '1';
                    BoolB_v  := InBool_v(1) = '1';
                    BoolC_v  := InBool_v(0) = '1';
                    check_equal(majority(BoolA_v, BoolB_v, BoolC_v), majority(InBool_v(2), InBool_v(1), InBool_v(0)) = '1',
                                "majority(" & to_string(InBool_v) & ")");
                end loop;

            elsif run("majority-integer") then
                check_equal(majority(1234, 1234, 1234), 1234, "all equal");
                check_equal(majority(0, 1234, 1234), 1234, "first copy differs");
                check_equal(majority(1234, -1, 1234), 1234, "second copy differs");
                check_equal(majority(1234, 1234, 4095), 1234, "third copy differs");
                check_equal(majority(-77, -77, 77), -77, "negative value");
                check_equal(majority(integer'high, 0, integer'high), integer'high, "largest value");
                check_equal(majority(integer'low, integer'low, -1), integer'low, "smallest value");
                -- Bitwise: 2#1100#, 2#1010#, 2#1001# give 2#1000#
                Integer_v := majority(12, 10, 9);
                check_equal(Integer_v, 8, "bitwise majority of three different values");

            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

end architecture;
