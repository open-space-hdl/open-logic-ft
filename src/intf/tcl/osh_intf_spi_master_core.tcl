#-----------------------------------------------------------------------------
#-  Copyright (c) 2024 by Oliver Bruendler
#-  Oliver Bruendler
#-----------------------------------------------------------------------------

# Scoped constraints for osh_intf_spi_master_core
# Load in vivado using "read_xdc -ref osh_intf_spi_master_core <path>/osh_intf_spi_master_core.tcl"
# The leading wildcards also match all copies of the registers for local and distributed TMR (g_chain[n].*, r_reg[n]*).
# Only sequential cells are selected, because synthesis names logic after the registers it drives.

# The MISO signal is synchronized through SCLK anyways. Constraints are given to
# make sure it arrives within one clock and to not hassle with timing errors
# which do not exist in reality

#Get MISO port
set in_ports [get_ports -scoped_to_current_instance -prop_thru_buffers -of_objects [get_nets *SpiMiso_i*]]
#Get clock (busy is not involved, any FF will do)
set latch_clk [get_clocks -of_objects [get_cells -filter {IS_SEQUENTIAL} *Busy*]]

#Set max delay 0 to ensure delay Port->FF is less than one clock period
set_input_delay -clock $latch_clk -add_delay -max 0.0 $in_ports

#Min delay does not play any role. Set to one clock period to avoid needless hold-warnings.
set_input_delay -clock $latch_clk -add_delay -min [get_property -min PERIOD $latch_clk] $in_ports
