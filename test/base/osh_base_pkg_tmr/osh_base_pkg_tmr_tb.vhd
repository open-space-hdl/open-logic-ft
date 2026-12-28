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

library osh;
    use osh.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity osh_base_pkg_tmr_tb is
    generic (
        runner_cfg     : string
    );
end entity;

architecture sim of osh_base_pkg_tmr_tb is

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
        variable Sl1_v      : tmr_sl_t(0 to 0);
        variable Slv1_v     : tmr_slv_t(0 to 0)(7 downto 0);
        variable Slv3_v     : tmr_slv_t(0 to 2)(7 downto 0);
    begin
        test_runner_setup(runner, runner_cfg);

        wait for 1 ns;

        while test_suite loop

            -- All eight combinations of three bits
            if run("tmrVote-std_logic") then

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
                    check_equal(tmrVote(In_v(2), In_v(1), In_v(0)), Expected_v, "tmrVote(" & to_string(In_v) & ")");
                end loop;

            -- Every copy outvoted in a different set of bits, index range of the first argument kept
            elsif run("tmrVote-std_logic_vector") then
                Slv_v := tmrVote(x"A5", x"A5", x"A5");
                check_equal(Slv_v, std_logic_vector'(x"A5"), "all equal");
                Slv_v := tmrVote(x"5A", x"A5", x"A5");
                check_equal(Slv_v, std_logic_vector'(x"A5"), "first copy differs in every bit");
                Slv_v := tmrVote(x"A5", x"00", x"A5");
                check_equal(Slv_v, std_logic_vector'(x"A5"), "second copy differs");
                Slv_v := tmrVote(x"A5", x"A5", x"FF");
                check_equal(Slv_v, std_logic_vector'(x"A5"), "third copy differs");
                -- Bits 7..4 outvoted in the first copy, bits 3..0 in the third copy
                Slv_v    := tmrVote(x"0F", x"FF", x"F0");
                check_equal(Slv_v, std_logic_vector'(x"FF"), "different copies outvoted per bit");
                SlvAsc_v := tmrVote(std_logic_vector'("1100"), std_logic_vector'("1010"), std_logic_vector'("1001"));
                check_equal(SlvAsc_v, std_logic_vector'("1000"), "ascending range");
                check_equal(tmrVote(std_logic_vector'("1100"), "1010", "1001")'left, 0, "range of the first argument");

            elsif run("tmrVote-unsigned") then
                Unsigned_v := tmrVote(to_unsigned(37, 6), to_unsigned(37, 6), to_unsigned(37, 6));
                check_equal(Unsigned_v, 37, "all equal");
                Unsigned_v := tmrVote(to_unsigned(0, 6), to_unsigned(37, 6), to_unsigned(37, 6));
                check_equal(Unsigned_v, 37, "first copy differs");
                Unsigned_v := tmrVote(to_unsigned(37, 6), to_unsigned(63, 6), to_unsigned(37, 6));
                check_equal(Unsigned_v, 37, "second copy differs");
                Unsigned_v := tmrVote(to_unsigned(37, 6), to_unsigned(37, 6), to_unsigned(26, 6));
                check_equal(Unsigned_v, 37, "third copy differs");

            elsif run("tmrVote-signed") then
                Signed_v := tmrVote(to_signed(-19, 6), to_signed(-19, 6), to_signed(-19, 6));
                check_equal(Signed_v, -19, "all equal");
                Signed_v := tmrVote(to_signed(18, 6), to_signed(-19, 6), to_signed(-19, 6));
                check_equal(Signed_v, -19, "first copy differs");
                Signed_v := tmrVote(to_signed(-19, 6), to_signed(31, 6), to_signed(-19, 6));
                check_equal(Signed_v, -19, "second copy differs");
                Signed_v := tmrVote(to_signed(-19, 6), to_signed(-19, 6), to_signed(-32, 6));
                check_equal(Signed_v, -19, "third copy differs");

            elsif run("tmrVote-boolean") then

                for i in 0 to 7 loop
                    InBool_v := std_logic_vector(to_unsigned(i, 3));
                    BoolA_v  := InBool_v(2) = '1';
                    BoolB_v  := InBool_v(1) = '1';
                    BoolC_v  := InBool_v(0) = '1';
                    check_equal(tmrVote(BoolA_v, BoolB_v, BoolC_v), tmrVote(InBool_v(2), InBool_v(1), InBool_v(0)) = '1',
                                "tmrVote(" & to_string(InBool_v) & ")");
                end loop;

            elsif run("tmrVote-integer") then
                check_equal(tmrVote(1234, 1234, 1234), 1234, "all equal");
                check_equal(tmrVote(0, 1234, 1234), 1234, "first copy differs");
                check_equal(tmrVote(1234, -1, 1234), 1234, "second copy differs");
                check_equal(tmrVote(1234, 1234, 4095), 1234, "third copy differs");
                check_equal(tmrVote(-77, -77, 77), -77, "negative value");
                check_equal(tmrVote(integer'high, 0, integer'high), integer'high, "largest value");
                check_equal(tmrVote(integer'low, integer'low, -1), integer'low, "smallest value");
                -- Bitwise: 2#1100#, 2#1010#, 2#1001# give 2#1000#
                Integer_v := tmrVote(12, 10, 9);
                check_equal(Integer_v, 8, "bitwise majority of three different values");

            -- One element per copy, a single copy is passed through
            elsif run("tmrVote-Arrays") then
                Sl1_v     := (others => '1');
                check_equal(tmrVote(Sl1_v), '1', "one copy, std_logic");
                check_equal(tmrVote(tmr_sl_t'('0', '1', '1')), '1', "first copy differs, std_logic");
                check_equal(tmrVote(tmr_sl_t'('0', '1', '0')), '0', "second copy differs, std_logic");
                Slv1_v    := (others => x"A5");
                check_equal(tmrVote(Slv1_v), std_logic_vector'(x"A5"), "one copy, std_logic_vector");
                Slv3_v    := (others => x"A5");
                Slv3_v(2) := x"5A";
                check_equal(tmrVote(Slv3_v), std_logic_vector'(x"A5"), "third copy differs, std_logic_vector");

            -- Number of copies of the logic (length of the mode), the registers and the memories
            elsif run("Modes") then
                check_equal(TmrNone_c'length, 1, "logic, none");
                check_equal(TmrLocal_c'length, 1, "logic, local");
                check_equal(TmrDistributed_c'length, 3, "logic, distributed");
                check_equal(tmrRegCopies(TmrNone_c), 1, "registers, none");
                check_equal(tmrRegCopies(TmrLocal_c), 3, "registers, local");
                check_equal(tmrRegCopies(TmrDistributed_c), 3, "registers, distributed");
                check_equal(tmrRamCopies(TmrNone_c, true), 1, "memories, none");
                check_equal(tmrRamCopies(TmrLocal_c, true), 1, "memories, local");
                check_equal(tmrRamCopies(TmrDistributed_c, true), 3, "memories, distributed");
                check_equal(tmrRamCopies(TmrDistributed_c, false), 1, "memories, distributed with a single memory");

            -- Only the three constants are valid modes
            elsif run("tmrModeValid") then
                check(tmrModeValid(TmrNone_c), "none");
                check(tmrModeValid(TmrLocal_c), "local");
                check(tmrModeValid(TmrDistributed_c), "distributed");
                check(not tmrModeValid((0 to 0 => Distributed)), "distributed with one copy");
                check(not tmrModeValid((0 to 2 => Local)), "local with three copies");

            elsif run("toTmrMode") then
                check(toTmrMode("NONE") = TmrNone_c, "NONE");
                check(toTmrMode("LOCAL") = TmrLocal_c, "LOCAL");
                check(toTmrMode("local") = TmrLocal_c, "local, lower case");
                check(toTmrMode("DISTRIBUTED") = TmrDistributed_c, "DISTRIBUTED");
                check(toTmrMode("abc") = TmrNone_c, "unknown string");

            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

end architecture;
