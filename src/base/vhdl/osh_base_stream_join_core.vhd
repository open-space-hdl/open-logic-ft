---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity packs the valid bytes of a stream: an input beat may hold fewer bytes than the
-- width (In_Be contiguous from lane 0), the output carries the bytes of each packet without
-- gaps, every output beat full except the last beat of the packet.
--
-- Documentation: doc/base/osh_base_stream_join.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_stream_join of Open Logic.
-- Wrappers:
--   osh_base_stream_join             plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_stream_join_dtmr        ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_stream_join_core is
    generic (
        Width_g : positive range 8 to 1024;
        Tmr_g   : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Signals
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid  : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Data   : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Be     : in    tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0) := (others => (others => '1'));
        In_Last   : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        -- Output
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Ready : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Be    : out   tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0);
        Out_Last  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_stream_join_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string   := "osh_base_stream_join";
    constant Bytes_c      : positive := Width_g / 8;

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
        Carry     : Bytes_t(0 to Bytes_c - 1);         -- bytes not yet output, from lane 0
        CarryCnt  : natural range 0 to Bytes_c;
        Flush     : std_logic;                          -- the carry is the last beat of a packet
        Out_Valid : std_logic;
        Out_Data  : std_logic_vector(Width_g - 1 downto 0);
        Out_Be    : std_logic_vector(Bytes_c - 1 downto 0);
        Out_Last  : std_logic;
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
            Carry     => tmrVote(Regs(0).Carry, Regs(1).Carry, Regs(2).Carry),
            CarryCnt  => tmrVote(Regs(0).CarryCnt, Regs(1).CarryCnt, Regs(2).CarryCnt),
            Flush     => tmrVote(Regs(0).Flush, Regs(1).Flush, Regs(2).Flush),
            Out_Valid => tmrVote(Regs(0).Out_Valid, Regs(1).Out_Valid, Regs(2).Out_Valid),
            Out_Data  => tmrVote(Regs(0).Out_Data, Regs(1).Out_Data, Regs(2).Out_Data),
            Out_Be    => tmrVote(Regs(0).Out_Be, Regs(1).Out_Be, Regs(2).Out_Be),
            Out_Last  => tmrVote(Regs(0).Out_Last, Regs(1).Out_Last, Regs(2).Out_Last)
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
        report "osh_base_stream_join_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
            variable InReady_v : std_logic;
            variable InBytes_v : Bytes_t(0 to Bytes_c - 1);
            variable InCnt_v   : natural range 0 to Bytes_c;
            variable Total_v   : natural range 0 to 2 * Bytes_c;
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

            -- *** Valid bytes of the input beat (In_Be contiguous from lane 0) ***
            InCnt_v := 0;

            for i in 0 to Bytes_c - 1 loop
                if In_Be(copy)(i) = '1' then
                    InCnt_v := i + 1;
                end if;
            end loop;

            Total_v := c.CarryCnt + InCnt_v;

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

            -- *** Input accepted when the output is free and no second beat of a packet end is pending ***
            if OutFree_v and (c.Flush = '0') then
                InReady_v := '1';
            else
                InReady_v := '0';
            end if;

            -- *** Pack ***
            if c.Flush = '1' then
                -- Second output beat of a packet end: the carry
                if OutFree_v then
                    v.Out_Data  := toData(c.Carry, c.CarryCnt);
                    v.Out_Be    := lanesBe(c.CarryCnt);
                    v.Out_Last  := '1';
                    v.Out_Valid := '1';
                    v.CarryCnt  := 0;
                    v.Flush     := '0';
                end if;
            elsif (InReady_v = '1') and (In_Valid(copy) = '1') then
                if Total_v > Bytes_c then
                    -- A full output beat, the rest stays in the carry (the last beat of the packet with In_Last)
                    v.Out_Data  := toData(Comb_v(0 to Bytes_c - 1), Bytes_c);
                    v.Out_Be    := (others => '1');
                    v.Out_Last  := '0';
                    v.Out_Valid := '1';
                    v.Carry     := Comb_v(Bytes_c to 2 * Bytes_c - 1);
                    v.CarryCnt  := Total_v - Bytes_c;
                    v.Flush     := In_Last(copy);
                elsif In_Last(copy) = '1' then
                    -- Last beat of the packet, also of a packet without any byte
                    v.Out_Data  := toData(Comb_v(0 to Bytes_c - 1), Total_v);
                    v.Out_Be    := lanesBe(Total_v);
                    v.Out_Last  := '1';
                    v.Out_Valid := '1';
                    v.CarryCnt  := 0;
                else
                    -- At most one beat of bytes: held, so that an empty closing beat can still mark the last of them
                    v.Carry    := Comb_v(0 to Bytes_c - 1);
                    v.CarryCnt := Total_v;
                end if;
            end if;

            -- *** Outputs ***
            In_Ready(copy) <= InReady_v;

            -- *** Assign to signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Outputs
        -------------------------------------------------------------------------------------------
        Out_Valid(copy) <= r_vote(copy).Out_Valid;
        Out_Data(copy)  <= r_vote(copy).Out_Data;
        Out_Be(copy)    <= r_vote(copy).Out_Be;
        Out_Last(copy)  <= r_vote(copy).Out_Last;

        -------------------------------------------------------------------------------------------
        -- Input Checks (simulation only)
        -------------------------------------------------------------------------------------------
        -- synthesis translate_off
        p_check : process (Clk) is
        begin
            if rising_edge(Clk) then
                if (Rst(copy) = '0') and (In_Valid(copy) = '1') then

                    for i in 0 to Bytes_c - 2 loop
                        assert not ((In_Be(copy)(i) = '0') and (In_Be(copy)(i + 1) = '1'))
                            report errorMessage(EntityName_c, "In_Be must be contiguous from lane 0")
                            severity error;
                    end loop;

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
                    r(i).Flush     <= '0';
                    r(i).Out_Valid <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;
