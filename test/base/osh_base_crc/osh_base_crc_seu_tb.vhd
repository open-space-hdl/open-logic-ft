---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of osh_base_crc (CRC-8, polynomial 0x07, initial value
-- 0xFF). A copy of the registers is upset by forcing its reset through a VHDL-2008 external name
-- for one clock cycle.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

library olo;
    use olo.osh_base_pkg_math.all;
    use olo.osh_base_pkg_logic.all;
    use olo.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity osh_base_crc_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean := false
    );
end entity;

architecture sim of osh_base_crc_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant Polynomial_c : std_logic_vector(7 downto 0) := x"07";
    constant InitValue_c  : std_logic_vector(7 downto 0) := x"FF";
    constant Beats_c      : positive                     := 4;
    constant ClkPeriod_c  : time                         := 10 ns;

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk       : std_logic                    := '0';
    signal Rst       : std_logic                    := '1';
    signal In_Data   : std_logic_vector(7 downto 0) := (others => '0');
    signal In_Valid  : std_logic                    := '0';
    signal In_Last   : std_logic                    := '0';
    signal Out_Crc   : std_logic_vector(7 downto 0);
    signal Out_Valid : std_logic;

    -- Ports of the DUT, one element per copy
    signal Out_CrcTmr   : tmr_slv_t(0 to 2)(7 downto 0);
    signal Out_ValidTmr : tmr_sl_t(0 to 2);
    signal RstTmr       : tmr_sl_t(0 to 2);

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                      := 0;
    signal UpsetCopies : std_logic_vector(0 to 2)     := "000";
    signal UpsetRst    : std_logic_vector(0 to 2)     := "000";
    signal ExpCrc      : std_logic_vector(7 downto 0) := (others => '0');
    signal Packets     : natural                      := 0;
    signal WrongCrc    : natural                      := 0;

    -----------------------------------------------------------------------------------------------
    -- Procedures
    -----------------------------------------------------------------------------------------------
    -- Copy mask with only copy c selected
    function oneCopy (c : natural) return std_logic_vector is
        variable Mask_v : std_logic_vector(0 to 2) := "000";
    begin
        Mask_v(c) := '1';
        return Mask_v;
    end function;

    -- Data byte b of packet p
    function packetByte (p : natural; b : natural) return std_logic_vector is
    begin
        return toUslv((37 * p + 11 * b + 5) mod 256, 8);
    end function;

    -- Reference CRC update with one byte (MSB first)
    function crcUpdate (Crc : std_logic_vector(7 downto 0); Data : std_logic_vector(7 downto 0))
        return std_logic_vector is
        variable Crc_v : std_logic_vector(7 downto 0) := Crc;
        variable Bit_v : std_logic;
    begin

        for i in 7 downto 0 loop
            Bit_v := Data(i) xor Crc_v(7);
            Crc_v := Crc_v(6 downto 0) & '0';
            if Bit_v = '1' then
                Crc_v := Crc_v xor Polynomial_c;
            end if;
        end loop;

        return Crc_v;
    end function;

    -- Send packets First to Last (one idle cycle between packets); request an upset of the given copies at the
    -- beat UpsetBeat of every packet
    procedure sendPackets (
        First              : natural;
        Last               : natural;
        UpsetBeat          : natural;
        Copies             : std_logic_vector(0 to 2);
        Rotate             : boolean;
        signal In_Data     : out std_logic_vector;
        signal In_Valid    : out std_logic;
        signal In_Last     : out std_logic;
        signal ExpCrc      : out std_logic_vector;
        signal UpsetCopies : out std_logic_vector(0 to 2);
        signal UpsetReq    : inout natural) is
        variable Crc_v : std_logic_vector(7 downto 0);
    begin

        for p in First to Last loop
            Crc_v := InitValue_c;

            for b in 0 to Beats_c - 1 loop
                In_Data  <= packetByte(p, b);
                In_Valid <= '1';
                Crc_v    := crcUpdate(Crc_v, packetByte(p, b));
                if b = Beats_c - 1 then
                    In_Last <= '1';
                    ExpCrc  <= Crc_v;
                else
                    In_Last <= '0';
                end if;
                if b = UpsetBeat mod Beats_c then
                    if Rotate then
                        UpsetCopies <= oneCopy(p mod 3);
                    else
                        UpsetCopies <= Copies;
                    end if;
                    UpsetReq <= UpsetReq + 1;
                end if;
                wait until falling_edge(Clk);
            end loop;

            In_Valid <= '0';
            In_Last  <= '0';
            wait until falling_edge(Clk);
            wait until falling_edge(Clk);
        end loop;

    end procedure;

begin

    -----------------------------------------------------------------------------------------------
    -- DUT
    -----------------------------------------------------------------------------------------------
    i_dut : entity olo.osh_base_crc_core
        generic map (
            DataWidth_g    => 8,
            Polynomial_g   => Polynomial_c,
            InitialValue_g => InitValue_c,
            AsyncReset_g   => AsyncReset_g,
            Tmr_g          => TmrDistributed_c
        )
        port map (
            Clk       => Clk,
            Rst       => RstTmr,
            In_Data   => (0 to 2 => In_Data),
            In_Valid  => (0 to 2 => In_Valid),
            In_Last   => (0 to 2 => In_Last),
            Out_Crc   => Out_CrcTmr,
            Out_Valid => Out_ValidTmr
        );

    -- Majority of the copies
    Out_Crc   <= tmrVote(Out_CrcTmr);
    Out_Valid <= tmrVote(Out_ValidTmr);

    -----------------------------------------------------------------------------------------------
    -- Clock
    -----------------------------------------------------------------------------------------------
    Clk <= not Clk after 0.5 * ClkPeriod_c;

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 100 us);

    p_control : process is
        variable Wrong_v   : natural;
        variable Packets_v : natural;
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until falling_edge(Clk);
            In_Valid <= '0';
            Rst      <= '1';
            wait for 5 * ClkPeriod_c;
            wait until falling_edge(Clk);
            Rst      <= '0';
            wait for 5 * ClkPeriod_c;
            wait until falling_edge(Clk);

            -- An upset of one copy at a time, at every beat of the packets, is masked: every CRC is correct
            if run("Upset-Single") then
                Wrong_v   := WrongCrc;
                Packets_v := Packets;

                for b in 0 to Beats_c - 1 loop
                    sendPackets(3 * b, 3 * b + 2, b, "000", true, In_Data, In_Valid, In_Last, ExpCrc, UpsetCopies,
                                UpsetReq);
                end loop;

                wait for 5 * ClkPeriod_c;
                check_equal(WrongCrc, Wrong_v, "CRC changed by an upset of one copy");
                check_equal(Packets - Packets_v, 3 * Beats_c, "CRC outputs missing");

            -- An upset of two copies at the same time in a packet is visible: the CRC is wrong (proves that the
            -- injection reaches every copy)
            elsif run("Upset-Double") then

                for c in 0 to 2 loop
                    Wrong_v := WrongCrc;
                    sendPackets(c, c, 1, not oneCopy(c), false, In_Data, In_Valid, In_Last, ExpCrc, UpsetCopies,
                                UpsetReq);
                    wait for 5 * ClkPeriod_c;
                    check(WrongCrc > Wrong_v, "CRC not changed by an upset of all copies but " & integer'image(c));
                end loop;

            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- CRC checker
    -----------------------------------------------------------------------------------------------
    p_check : process (Clk) is
    begin
        if rising_edge(Clk) then
            if Out_Valid = '1' and Rst = '0' then
                Packets <= Packets + 1;
                if Out_Crc /= ExpCrc then
                    WrongCrc <= WrongCrc + 1;
                end if;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------------------------------
    -- Upset injection: the registers of the selected copies are reset for one clock cycle
    -----------------------------------------------------------------------------------------------
    g_upset : for c in 0 to 2 generate

        p_upset : process is
        begin
            wait on UpsetReq;
            if UpsetCopies(c) = '1' then
                wait until rising_edge(Clk);
                wait for 0.25 * ClkPeriod_c;
                UpsetRst(c) <= '1';
                wait until rising_edge(Clk);
                wait for 0.25 * ClkPeriod_c;
                UpsetRst(c) <= '0';
            end if;
        end process;

        RstTmr(c) <= Rst or UpsetRst(c);

    end generate;

end architecture;
