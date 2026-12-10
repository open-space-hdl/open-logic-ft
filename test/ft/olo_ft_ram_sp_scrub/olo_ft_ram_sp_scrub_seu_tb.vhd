---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Upset tests of the local TMR (Tmr_g) of olo_ft_ram_sp_scrub: the registers of the scrubber, the
-- read valid pipeline of the RAM and the pipeline stage of the decoder. A copy of a register block
-- is upset by forcing its reset through a VHDL-2008 external name for one clock cycle.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

library olo;
    use olo.olo_base_pkg_math.all;
    use olo.olo_base_pkg_logic.all;
    use olo.olo_ft_pkg_ecc.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity olo_ft_ram_sp_scrub_seu_tb is
    generic (
        runner_cfg   : string;
        AsyncReset_g : boolean := false
    );
end entity;

architecture sim of olo_ft_ram_sp_scrub_seu_tb is

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    constant Depth_c      : positive := 16;
    constant Width_c      : positive := 16;
    constant Latency_c    : positive := 2;                -- RamRdLatency_g 1 + EccPipeline_g 1
    constant PassCycles_c : positive := Depth_c * (Latency_c + 2);
    constant ClkPeriod_c  : time     := 10 ns;
    constant BlkScrub_c   : natural  := 0;
    constant BlkRdValid_c : natural  := 1;
    constant BlkDecoder_c : natural  := 2;

    type ExpAddr_t is array (1 to Latency_c) of natural;

    subtype Block_t is natural range 0 to 2;

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    signal Clk            : std_logic                                        := '0';
    signal Rst            : std_logic                                        := '1';
    signal Addr           : std_logic_vector(log2ceil(Depth_c) - 1 downto 0) := (others => '0');
    signal WrEna          : std_logic                                        := '0';
    signal WrData         : std_logic_vector(Width_c - 1 downto 0)           := (others => '0');
    signal RdEna          : std_logic                                        := '0';
    signal RdData         : std_logic_vector(Width_c - 1 downto 0);
    signal RdValid        : std_logic;
    signal Scrub_PassDone : std_logic;

    -----------------------------------------------------------------------------------------------
    -- TB Signals
    -----------------------------------------------------------------------------------------------
    signal UpsetReq    : natural                          := 0;
    signal UpsetCopies : std_logic_vector(0 to 2)         := "000";
    signal UpsetBlock  : Block_t                          := 0;
    signal ExpValid    : std_logic_vector(1 to Latency_c) := (others => '0');
    signal ExpAddr     : ExpAddr_t                        := (others => 0);
    signal CheckReads  : boolean                          := false;
    signal ReadErrors  : natural                          := 0;
    signal ReadsOk     : natural                          := 0;
    signal WrongGaps   : natural                          := 0;
    signal Passes      : natural                          := 0;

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

    -- Content of word a
    function wordValue (a : natural) return std_logic_vector is
    begin
        return toUslv(16#1357# + 16#0101# * a, Width_c);
    end function;

    -- Continuous reads of every word, twice; an upset of the given copies of a block is requested every 7 cycles
    procedure readAll (
        Blk                : Block_t;
        Copies             : std_logic_vector(0 to 2);
        Rotate             : boolean;
        signal Addr        : out std_logic_vector;
        signal RdEna       : out std_logic;
        signal CheckReads  : out boolean;
        signal UpsetBlock  : out Block_t;
        signal UpsetCopies : out std_logic_vector(0 to 2);
        signal UpsetReq    : inout natural) is
    begin
        CheckReads <= true;

        for i in 0 to 2 * Depth_c - 1 loop
            wait until falling_edge(Clk);
            Addr  <= toUslv(i mod Depth_c, Addr'length);
            RdEna <= '1';
            if i mod 7 = 3 then
                UpsetBlock <= Blk;
                if Rotate then
                    UpsetCopies <= oneCopy((i / 7) mod 3);
                else
                    UpsetCopies <= Copies;
                end if;
                UpsetReq <= UpsetReq + 1;
            end if;
        end loop;

        wait until falling_edge(Clk);
        RdEna      <= '0';
        wait for (Latency_c + 3) * ClkPeriod_c;
        CheckReads <= false;
    end procedure;

begin

    -----------------------------------------------------------------------------------------------
    -- DUT
    -----------------------------------------------------------------------------------------------
    i_dut : entity olo.olo_ft_ram_sp_scrub
        generic map (
            Depth_g        => Depth_c,
            Width_g        => Width_c,
            RamRdLatency_g => 1,
            EccPipeline_g  => 1,
            ScrubClkHz_g   => 100.0e6,
            AsyncReset_g   => AsyncReset_g,
            Tmr_g          => true
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            Addr           => Addr,
            WrEna          => WrEna,
            WrData         => WrData,
            RdEna          => RdEna,
            RdData         => RdData,
            RdValid        => RdValid,
            Scrub_PassDone => Scrub_PassDone
        );

    -----------------------------------------------------------------------------------------------
    -- Clock
    -----------------------------------------------------------------------------------------------
    Clk <= not Clk after 0.5 * ClkPeriod_c;

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 1 ms);

    p_control : process is
        variable Errors_v : natural;
        variable Gaps_v   : natural;
        variable Passes_v : natural;
        variable Reads_v  : natural;
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until falling_edge(Clk);
            RdEna <= '0';
            WrEna <= '0';
            Rst   <= '1';
            wait for 5 * ClkPeriod_c;
            wait until falling_edge(Clk);
            Rst   <= '0';

            -- Content of every word
            for a in 0 to Depth_c - 1 loop
                wait until falling_edge(Clk);
                Addr   <= toUslv(a, Addr'length);
                WrData <= wordValue(a);
                WrEna  <= '1';
            end loop;

            wait until falling_edge(Clk);
            WrEna <= '0';

            -- An upset of one copy at a time is masked: the scrub passes keep their cadence, every read returns the
            -- written word with its read valid
            if run("Upset-Single") then
                -- Scrubber, user idle: three passes with upsets
                wait until rising_edge(Clk) and Scrub_PassDone = '1';
                Gaps_v   := WrongGaps;
                Passes_v := Passes;

                for i in 0 to 3 * PassCycles_c / 7 loop
                    wait for 7 * ClkPeriod_c;
                    UpsetBlock  <= BlkScrub_c;
                    UpsetCopies <= oneCopy(i mod 3);
                    UpsetReq    <= UpsetReq + 1;
                end loop;

                wait until rising_edge(Clk) and Scrub_PassDone = '1';
                wait until falling_edge(Clk); -- The monitor counts at the clock edge
                check_equal(WrongGaps, Gaps_v, "Scrub pass cadence changed by an upset of one copy");
                check(Passes - Passes_v >= 3, "Scrub passes missing");

                -- Read valid pipeline and decoder pipeline, continuous reads
                Errors_v := ReadErrors;
                Reads_v  := ReadsOk;
                readAll(BlkRdValid_c, "000", true, Addr, RdEna, CheckReads, UpsetBlock, UpsetCopies, UpsetReq);
                readAll(BlkDecoder_c, "000", true, Addr, RdEna, CheckReads, UpsetBlock, UpsetCopies, UpsetReq);
                check_equal(ReadErrors, Errors_v, "Read changed by an upset of one copy");
                check_equal(ReadsOk - Reads_v, 4 * Depth_c, "Reads missing");

            -- An upset of two copies at the same time is visible (proves that the injection reaches every copy of every
            -- block): reads lose their valid, the scrub pass restarts
            elsif run("Upset-Double") then

                for c in 0 to 2 loop
                    Errors_v := ReadErrors;
                    readAll(BlkRdValid_c, not oneCopy(c), false, Addr, RdEna, CheckReads, UpsetBlock, UpsetCopies, UpsetReq);
                    check(ReadErrors > Errors_v, "Read valid pipeline: no effect of an upset of all copies but " & integer'image(c));
                    Errors_v := ReadErrors;
                    readAll(BlkDecoder_c, not oneCopy(c), false, Addr, RdEna, CheckReads, UpsetBlock, UpsetCopies, UpsetReq);
                    check(ReadErrors > Errors_v, "Decoder pipeline: no effect of an upset of all copies but " & integer'image(c));

                    -- Scrubber: upset in the middle of a pass
                    wait until rising_edge(Clk) and Scrub_PassDone = '1';
                    Gaps_v      := WrongGaps;
                    wait for (PassCycles_c / 2) * ClkPeriod_c;
                    UpsetBlock  <= BlkScrub_c;
                    UpsetCopies <= not oneCopy(c);
                    UpsetReq    <= UpsetReq + 1;
                    wait until rising_edge(Clk) and Scrub_PassDone = '1';
                    wait until falling_edge(Clk);
                    check(WrongGaps > Gaps_v, "Scrubber: no effect of an upset of all copies but " & integer'image(c));
                end loop;

            end if;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Read checker: RdValid follows RdEna after the read latency, RdData is the word read
    -----------------------------------------------------------------------------------------------
    p_reads : process (Clk) is
    begin
        if rising_edge(Clk) then
            ExpValid <= RdEna & ExpValid(1 to Latency_c - 1);
            ExpAddr  <= fromUslv(Addr) & ExpAddr(1 to Latency_c - 1);
        end if;
        if falling_edge(Clk) and CheckReads then
            if RdValid /= ExpValid(Latency_c) then
                ReadErrors <= ReadErrors + 1;
            elsif RdValid = '1' then
                if RdData /= wordValue(ExpAddr(Latency_c)) then
                    ReadErrors <= ReadErrors + 1;
                else
                    ReadsOk <= ReadsOk + 1;
                end if;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------------------------------
    -- Scrub pass cadence monitor (passes without user traffic and without reset)
    -----------------------------------------------------------------------------------------------
    p_passes : process (Clk) is
        variable Cycles_v : natural := 0;
        variable Ref_v    : boolean := false;
    begin
        if rising_edge(Clk) then
            Cycles_v := Cycles_v + 1;
            if Rst = '1' or RdEna = '1' or WrEna = '1' then
                Ref_v := false;
            elsif Scrub_PassDone = '1' then
                if Ref_v and Cycles_v /= PassCycles_c then
                    WrongGaps <= WrongGaps + 1;
                end if;
                Passes   <= Passes + 1;
                Cycles_v := 0;
                Ref_v    := true;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------------------------------
    -- Upset injection: the reset of the selected copies of the selected block is forced for one clock cycle
    -----------------------------------------------------------------------------------------------
    g_upset : for c in 0 to 2 generate

        p_upset : process is
            alias RstScrub   is << signal .olo_ft_ram_sp_scrub_seu_tb.i_dut.i_scrubber.g_reg_tmr.g_copy(c).CopyRst : std_logic >>;
            alias RstRdValid is << signal .olo_ft_ram_sp_scrub_seu_tb.i_dut.i_ram_sp.i_ram.g_rdvalid_tmr.g_copy(c).CopyRst :
                std_logic >>;
            -- vsg_off length_001
            alias RstDecoder is << signal .olo_ft_ram_sp_scrub_seu_tb.i_dut.i_ram_sp.i_dec.i_pl2.g_nonzero.g_stages(0).i_stg.g_nrdy.g_reg_tmr.g_copy(c).CopyRst :
                std_logic >>;
        -- vsg_on length_001
        begin
            wait on UpsetReq;
            if UpsetCopies(c) = '1' then
                wait until rising_edge(Clk);
                wait for 0.25 * ClkPeriod_c;

                case UpsetBlock is
                    when BlkScrub_c => RstScrub <= force '1';
                    when BlkRdValid_c => RstRdValid <= force '1';
                    when others => RstDecoder <= force '1';
                end case;

                wait until rising_edge(Clk);
                wait for 0.25 * ClkPeriod_c;

                case UpsetBlock is
                    when BlkScrub_c => RstScrub <= release;
                    when BlkRdValid_c => RstRdValid <= release;
                    when others => RstDecoder <= release;
                end case;

            end if;
        end process;

    end generate;

end architecture;
