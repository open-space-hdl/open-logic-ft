---------------------------------------------------------------------------------------------------
-- Copyright (c) 2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a simple data-width conversion between arbitrary input and output
-- widths.
--
-- Documentation: doc/base/osh_base_wconv_n2m.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_wconv_n2m of Open Logic.
-- Wrappers:
--   osh_base_wconv_n2m               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_wconv_n2m_dtmr          ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_wconv_n2m_core is
    generic (
        InWidth_g  : positive   := 16;
        OutWidth_g : positive   := 24;
        UseBe_g    : boolean    := false;
        Tmr_g      : tmr_mode_t := TmrNone_c
    );
    port (
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        In_Valid  : in    tmr_sl_t(Tmr_g'range)                              := (others => '1');
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Data   : in    tmr_slv_t(Tmr_g'range)(InWidth_g - 1 downto 0);
        In_Be     : in    tmr_slv_t(Tmr_g'range)(InWidth_g / 8 - 1 downto 0) := (others => (others => '1'));
        In_Last   : in    tmr_sl_t(Tmr_g'range)                              := (others => '0');
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Ready : in    tmr_sl_t(Tmr_g'range)                              := (others => '1');
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(OutWidth_g - 1 downto 0);
        Out_Be    : out   tmr_slv_t(Tmr_g'range)(OutWidth_g / 8 - 1 downto 0);
        Out_Last  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_wconv_n2m_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c   : string   := "osh_base_wconv_n2m";
    constant MaxChunkSize_c : positive := greatestCommonFactor(InWidth_g, OutWidth_g);
    constant ChunkSize_c    : positive := choose(UseBe_g, 8, MaxChunkSize_c);
    constant SrWidth_c      : positive := choose(OutWidth_g > InWidth_g, 2*OutWidth_g, OutWidth_g+InWidth_g);
    constant OutChunks_c    : positive := OutWidth_g / ChunkSize_c;
    constant InChunks_c     : positive := InWidth_g / ChunkSize_c;

    -- *** Two Process Method ***
    type TwoProcess_r is record
        ChunkCnt    : integer range 0 to SrWidth_c / ChunkSize_c - 1;
        ShiftReg    : std_logic_vector(SrWidth_c - 1 downto 0);
        LastChunk   : std_logic_vector(SrWidth_c / ChunkSize_c - 1 downto 0);
        LastPending : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            ChunkCnt    => tmrVote(Regs(0).ChunkCnt, Regs(1).ChunkCnt, Regs(2).ChunkCnt),
            ShiftReg    => tmrVote(Regs(0).ShiftReg, Regs(1).ShiftReg, Regs(2).ShiftReg),
            LastChunk   => tmrVote(Regs(0).LastChunk, Regs(1).LastChunk, Regs(2).LastChunk),
            LastPending => tmrVote(Regs(0).LastPending, Regs(1).LastPending, Regs(2).LastPending)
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
        report "osh_base_wconv_n2m_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- assertions
    assert (UseBe_g = false) or ((InWidth_g mod 8 = 0) and (OutWidth_g mod 8 = 0))
        report errorMessage(EntityName_c, "Byte Enables are only supported for byte-aligned InWidht_g and OutWidth_g")
        severity failure;

    -- Implement conversion logic only if required
    g_convert : if OutWidth_g /= InWidth_g generate

        g_copy : for copy in Tmr_g'range generate

            p_comb : process (all) is
                variable c, v         : TwoProcess_r;
                variable Out_Valid_v  : std_logic;
                variable Offset_v     : natural range 0 to SrWidth_c - 1;
                variable IsLastBeat_v : std_logic;
            begin
                -- *** hold variables stable ***
                c := r_vote(copy);
                v := c;

                -- Output transaction
                Out_Valid_v  := '0';
                IsLastBeat_v := or c.LastChunk(OutChunks_c - 1 downto 0);
                if (c.ChunkCnt >= OutChunks_c) or (IsLastBeat_v = '1') then
                    Out_Valid_v := '1';
                end if;
                if Out_Valid_v = '1' and Out_Ready(copy) = '1' then
                    -- Clear after last beat
                    if IsLastBeat_v = '1' then
                        v.ChunkCnt    := 0;
                        v.ShiftReg    := (others => '0');
                        v.LastChunk   := (others => '0');
                        v.LastPending := '0';
                    -- Normal Operation
                    else
                        v.ChunkCnt  := c.ChunkCnt - OutChunks_c;
                        v.ShiftReg  := zerosVector(OutWidth_g) & c.ShiftReg(c.ShiftReg'high downto OutWidth_g);
                        v.LastChunk := zerosVector(OutChunks_c) & c.LastChunk(c.LastChunk'high downto OutChunks_c);
                    end if;
                end if;
                Out_Valid(copy) <= Out_Valid_v;
                Out_Data(copy)  <= c.ShiftReg(OutWidth_g - 1 downto 0);
                Out_Last(copy)  <= IsLastBeat_v;
                -- Output byte enables
                if UseBe_g = true then
                    Out_Be(copy) <= (others => '0');

                    -- Loop through all byte-enable signals
                    for byte in 0 to OutChunks_c-1 loop
                        Out_Be(copy)(byte) <= '1';
                        if c.LastChunk(byte) = '1' then
                            exit;
                        end if;
                    end loop;

                else
                    Out_Be(copy) <= (others => '1');
                end if;

                -- Shift in new data if required
                In_Ready(copy) <= '0';
                -- On last beat in blockage, do not accept data
                if (v.ChunkCnt < OutChunks_c) and (v.LastPending = '0') then

                    In_Ready(copy) <= not Rst(copy);
                    if In_Valid(copy) = '1' then
                        -- Insert dat ainto shift register
                        Offset_v                                             := v.ChunkCnt*ChunkSize_c;
                        v.ShiftReg(Offset_v + InWidth_g - 1 downto Offset_v) := In_Data(copy);

                        -- Select last chunk for byte-enables (based on byte enables)
                        if UseBe_g = true then
                            -- Assert last chunk on correct byte (default)
                            v.LastChunk(v.ChunkCnt + InChunks_c-1) := In_Last(copy);

                            -- Loop through all byte-enables
                            for byte in 0 to InChunks_c-2 loop
                                if In_Be(copy)(byte) = '1' and In_Be(copy)(byte+1) = '0' then
                                    v.LastChunk(v.ChunkCnt + byte)         := In_Last(copy); -- set last chunk
                                    v.LastChunk(v.ChunkCnt + InChunks_c-1) := '0'; -- override default
                                    exit;
                                end if;
                            end loop;

                        -- Select last chunk with disabled byte-enables
                        else
                            v.LastChunk(v.ChunkCnt + InChunks_c-1) := In_Last(copy);
                        end if;
                        v.ChunkCnt    := v.ChunkCnt + InChunks_c;
                        v.LastPending := In_Last(copy);
                    end if;
                end if;

                -- *** assign signal ***
                r_next(copy) <= v;
            end process;

            -- Check correct BE usage of accepted beats at the clock edge: in p_comb the check would also see byte
            -- enables and last of a source that settle in different delta cycles
            -- synthesis translate_off
            p_check : process (Clk) is
            begin
                if rising_edge(Clk) then
                    if UseBe_g and (In_Valid(copy) = '1') and (In_Ready(copy) = '1') then
                        assert (In_Last(copy) = '1') or (In_Be(copy) = onesVector(In_Be(copy)'length))
                            report errorMessage(EntityName_c, "Incomplete byte enables are only supported for last beat")
                            severity failure;
                    end if;
                end if;
            end process;

            -- synthesis translate_on

        end generate;

        g_reg : for i in r'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    r(i) <= r_next(Src_c);
                    if Rst(Src_c) = '1' then
                        r(i).ShiftReg    <= (others => '0');
                        r(i).ChunkCnt    <= 0;
                        r(i).LastChunk   <= (others => '0');
                        r(i).LastPending <= '0';
                    end if;
                end if;
            end process;

        end generate;

    end generate;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- No conversion required
        g_equalwidth : if OutWidth_g = InWidth_g generate
            Out_Valid(copy) <= In_Valid(copy);
            Out_Data(copy)  <= In_Data(copy);
            Out_Be(copy)    <= In_Be(copy) when UseBe_g else (others => '1');
            Out_Last(copy)  <= In_Last(copy);
            In_Ready(copy)  <= Out_Ready(copy);

        end generate;

    end generate;

end architecture;
