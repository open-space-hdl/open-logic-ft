---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity cuts the packets of a stream into segments of a size given per segment in bytes:
-- every segment starts in lane 0 and ends with Out_Last, the segment in which the input packet
-- ends is marked by Out_InLast.
--
-- Documentation: doc/base/osh_base_stream_split.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_stream_split of Open Logic.
-- Wrappers:
--   osh_base_stream_split            plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_stream_split_dtmr       ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_stream_split_core is
    generic (
        Width_g      : positive range 8 to 1024;
        MaxSegSize_g : positive range 1 to 2**30 - 1;
        Tmr_g        : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Signals
        Clk        : in    std_logic;
        Rst        : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid   : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        In_Ready   : out   tmr_sl_t(Tmr_g'range);
        In_Data    : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Be      : in    tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0) := (others => (others => '1'));
        In_Last    : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        -- Segment Commands
        Seg_Valid  : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        Seg_Ready  : out   tmr_sl_t(Tmr_g'range);
        Seg_Size   : in    tmr_slv_t(Tmr_g'range)(log2ceil(MaxSegSize_g + 1) - 1 downto 0);
        -- Output
        Out_Valid  : out   tmr_sl_t(Tmr_g'range);
        Out_Ready  : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Be     : out   tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0);
        Out_Last   : out   tmr_sl_t(Tmr_g'range);
        Out_InLast : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_stream_split_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string   := "osh_base_stream_split";
    constant Bytes_c      : positive := Width_g / 8;
    constant SizeBits_c   : positive := log2ceil(MaxSegSize_g + 1);

    -- *** Types ***
    subtype Byte_t is std_logic_vector(7 downto 0);
    type Bytes_t is array (natural range <>) of Byte_t;

    -- *** Functions ***
    -- Bytes of a data vector, lane 0 first
    function toBytes (Data : std_logic_vector) return Bytes_t is
        variable Bytes_v : Bytes_t(0 to Data'length / 8 - 1);
    begin

        for i in Bytes_v'range loop
            Bytes_v(i) := Data(Data'low + 8 * i + 7 downto Data'low + 8 * i);
        end loop;

        return Bytes_v;
    end function;

    -- Data vector of the first Count bytes, the other lanes zero
    function toData (
        Bytes : Bytes_t;
        Count : natural) return std_logic_vector is
        variable Data_v : std_logic_vector(Width_g - 1 downto 0);
    begin

        for i in 0 to Bytes_c - 1 loop
            if i < Count then
                Data_v(8 * i + 7 downto 8 * i) := Bytes(Bytes'low + i);
            else
                Data_v(8 * i + 7 downto 8 * i) := (others => '0');
            end if;
        end loop;

        return Data_v;
    end function;

    -- Byte enables of the lanes 0 to Count - 1
    function lanesBe (Count : natural) return std_logic_vector is
        variable Be_v : std_logic_vector(Bytes_c - 1 downto 0);
    begin

        for i in 0 to Bytes_c - 1 loop
            if i < Count then
                Be_v(i) := '1';
            else
                Be_v(i) := '0';
            end if;
        end loop;

        return Be_v;
    end function;

    -- *** Two Process Method ***
    type TwoProcess_r is record
        Carry      : Bytes_t(0 to Bytes_c - 1);         -- bytes not yet output, from lane 0
        CarryCnt   : natural range 0 to Bytes_c;
        CarryLast  : std_logic;                          -- the carry holds the end of a packet
        SegActive  : std_logic;
        SegRem     : natural range 0 to 2**SizeBits_c - 1; -- bytes of the active segment not yet output
        Out_Valid  : std_logic;
        Out_Data   : std_logic_vector(Width_g - 1 downto 0);
        Out_Be     : std_logic_vector(Bytes_c - 1 downto 0);
        Out_Last   : std_logic;
        Out_InLast : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Bytes_t) return Bytes_t is
        variable Result_v : Bytes_t(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Carry      => tmrVote(Regs(0).Carry, Regs(1).Carry, Regs(2).Carry),
            CarryCnt   => tmrVote(Regs(0).CarryCnt, Regs(1).CarryCnt, Regs(2).CarryCnt),
            CarryLast  => tmrVote(Regs(0).CarryLast, Regs(1).CarryLast, Regs(2).CarryLast),
            SegActive  => tmrVote(Regs(0).SegActive, Regs(1).SegActive, Regs(2).SegActive),
            SegRem     => tmrVote(Regs(0).SegRem, Regs(1).SegRem, Regs(2).SegRem),
            Out_Valid  => tmrVote(Regs(0).Out_Valid, Regs(1).Out_Valid, Regs(2).Out_Valid),
            Out_Data   => tmrVote(Regs(0).Out_Data, Regs(1).Out_Data, Regs(2).Out_Data),
            Out_Be     => tmrVote(Regs(0).Out_Be, Regs(1).Out_Be, Regs(2).Out_Be),
            Out_Last   => tmrVote(Regs(0).Out_Last, Regs(1).Out_Last, Regs(2).Out_Last),
            Out_InLast => tmrVote(Regs(0).Out_InLast, Regs(1).Out_InLast, Regs(2).Out_InLast)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
    attribute preserve of r                   : signal is Keep_c;
    attribute dont_merge of r                 : signal is Keep_c;
    attribute syn_preserve of r               : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next      : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_stream_split_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert Width_g mod 8 = 0
        report errorMessage(EntityName_c, "Width_g must be a multiple of 8")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v      : TwoProcess_r;
            variable OutFree_v : boolean;
            variable Active_v  : boolean;
            variable Rem_v     : natural range 0 to 2**SizeBits_c - 1;
            variable RemBeat_v : natural range 0 to Bytes_c;
            variable InReady_v : std_logic;
            variable Take_v    : boolean;
            variable InBytes_v : Bytes_t(0 to Bytes_c - 1);
            variable InCnt_v   : natural range 0 to Bytes_c;
            variable Avail_v   : natural range 0 to 2 * Bytes_c;
            variable LastIn_v  : std_logic;
            variable Comb_v    : Bytes_t(0 to 2 * Bytes_c - 1);
        begin
            -- *** hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Output handshake ***
            if Out_Ready(copy) = '1' then
                v.Out_Valid := '0';
            end if;
            OutFree_v := (c.Out_Valid = '0') or (Out_Ready(copy) = '1');

            -- *** Segment command: taken while no segment is active, applies in the same clock cycle ***
            if c.SegActive = '1' then
                Active_v := true;
                Rem_v    := c.SegRem;
            elsif Seg_Valid(copy) = '1' then
                Active_v    := true;
                Rem_v       := to_integer(unsigned(Seg_Size(copy)));
                v.SegActive := '1';
                v.SegRem    := Rem_v;
            else
                Active_v := false;
                Rem_v    := 0;
            end if;

            -- Bytes of the next output beat of the segment
            if Rem_v < Bytes_c then
                RemBeat_v := Rem_v;
            else
                RemBeat_v := Bytes_c;
            end if;

            -- *** Valid bytes of the input beat (In_Be contiguous from lane 0) ***
            InCnt_v := 0;

            for i in 0 to Bytes_c - 1 loop
                if In_Be(copy)(i) = '1' then
                    InCnt_v := i + 1;
                end if;
            end loop;

            -- *** Input accepted while a segment is active, the output is free, the carry holds no packet end and
            --     at most the bytes of the next output beat ***
            if Active_v and OutFree_v and (c.CarryLast = '0') and (c.CarryCnt <= RemBeat_v) then
                InReady_v := '1';
            else
                InReady_v := '0';
            end if;
            Take_v := (InReady_v = '1') and (In_Valid(copy) = '1');

            if Take_v then
                Avail_v  := c.CarryCnt + InCnt_v;
                LastIn_v := In_Last(copy);
            else
                Avail_v  := c.CarryCnt;
                LastIn_v := c.CarryLast;
            end if;

            -- *** Carry bytes followed by the input bytes ***
            InBytes_v := toBytes(In_Data(copy));

            for j in 0 to Bytes_c - 1 loop
                if j < c.CarryCnt then
                    Comb_v(j) := c.Carry(j);
                else
                    Comb_v(j) := InBytes_v(j - c.CarryCnt);
                end if;
            end loop;

            for j in Bytes_c to 2 * Bytes_c - 1 loop
                if j - c.CarryCnt < Bytes_c then
                    Comb_v(j) := InBytes_v(j - c.CarryCnt);
                else
                    Comb_v(j) := (others => '0');
                end if;
            end loop;

            -- *** Split ***
            if Active_v and OutFree_v then
                if (LastIn_v = '1') and (Avail_v <= RemBeat_v) then
                    -- The packet ends in this beat: the last beat of the segment (also a packet without any byte)
                    v.Out_Data   := toData(Comb_v(0 to Bytes_c - 1), Avail_v);
                    v.Out_Be     := lanesBe(Avail_v);
                    v.Out_Last   := '1';
                    v.Out_InLast := '1';
                    v.Out_Valid  := '1';
                    v.CarryCnt   := 0;
                    v.CarryLast  := '0';
                    v.SegActive  := '0';
                elsif Avail_v > RemBeat_v then
                    -- A beat of the segment, the rest stays in the carry
                    v.Out_Data   := toData(Comb_v(0 to Bytes_c - 1), RemBeat_v);
                    v.Out_Be     := lanesBe(RemBeat_v);
                    v.Out_InLast := '0';
                    v.Out_Valid  := '1';

                    for i in 0 to Bytes_c - 1 loop
                        v.Carry(i) := Comb_v(RemBeat_v + i);
                    end loop;

                    v.CarryCnt  := Avail_v - RemBeat_v;
                    v.CarryLast := LastIn_v;
                    v.SegRem    := Rem_v - RemBeat_v;
                    if Rem_v <= Bytes_c then
                        v.Out_Last  := '1';
                        v.SegActive := '0';
                    else
                        v.Out_Last := '0';
                    end if;
                else
                    -- At most the bytes of this output beat: held, so that an empty closing beat can still mark them
                    v.Carry    := Comb_v(0 to Bytes_c - 1);
                    v.CarryCnt := Avail_v;
                end if;
            end if;

            -- *** Outputs ***
            In_Ready(copy)  <= InReady_v;
            Seg_Ready(copy) <= not c.SegActive;

            -- *** Assign to signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Outputs
        -------------------------------------------------------------------------------------------
        Out_Valid(copy)  <= r_vote(copy).Out_Valid;
        Out_Data(copy)   <= r_vote(copy).Out_Data;
        Out_Be(copy)     <= r_vote(copy).Out_Be;
        Out_Last(copy)   <= r_vote(copy).Out_Last;
        Out_InLast(copy) <= r_vote(copy).Out_InLast;

        -------------------------------------------------------------------------------------------
        -- Input Checks (simulation only)
        -------------------------------------------------------------------------------------------
        -- synthesis translate_off
        p_check : process (Clk) is
        begin
            if rising_edge(Clk) then
                if Rst(copy) = '0' then
                    if In_Valid(copy) = '1' then

                        for i in 0 to Bytes_c - 2 loop
                            assert not ((In_Be(copy)(i) = '0') and (In_Be(copy)(i + 1) = '1'))
                                report errorMessage(EntityName_c, "In_Be must be contiguous from lane 0")
                                severity error;
                        end loop;

                    end if;
                    if (Seg_Valid(copy) = '1') and (r_vote(copy).SegActive = '0') then
                        assert (unsigned(Seg_Size(copy)) >= 1) and (unsigned(Seg_Size(copy)) <= MaxSegSize_g)
                            report errorMessage(EntityName_c, "Seg_Size must be 1 to MaxSegSize_g")
                            severity error;
                    end if;
                end if;
            end if;
        end process;

        -- synthesis translate_on

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Process
    -----------------------------------------------------------------------------------------------
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).CarryCnt  <= 0;
                    r(i).CarryLast <= '0';
                    r(i).SegActive <= '0';
                    r(i).Out_Valid <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;
