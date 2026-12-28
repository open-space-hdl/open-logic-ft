#-----------------------------------------------------------------------------
#-  Copyright (c) 2024 by Oliver Bruendler
#-  Oliver Bruendler
#-----------------------------------------------------------------------------

# Scoped constraints for osh_intf_sync_core
# Load in vivado using "read_xdc -ref osh_intf_sync_core <path>/osh_intf_sync_core.tcl"
# The leading wildcards also match all copies of the registers for local and distributed TMR (g_chain[n].*, r_reg[n]*).
# Only sequential cells are selected, because synthesis names logic after the registers it drives.

#Get D-Pins of Input FFs
set in_ffs [get_pins -of_objects [get_cells -filter {IS_SEQUENTIAL} *Reg0*] -filter {REF_PIN_NAME == D}]
#Get Ports connected to those nets
set in_ports [get_ports -scoped_to_current_instance -prop_thru_buffers -of_objects [get_nets -of_objects $in_ffs]]
#Get clock
set latch_clk [get_clocks -of_objects [get_cells -filter {IS_SEQUENTIAL} *Reg0*]]

#Set max delay to ensure delay Port->FF is less than one clock period
set_max_delay -datapath_only [get_property -min PERIOD $latch_clk] -from $in_ports

#Make sure the first FF is not placed in the IOB. This ensures both FFs are placed in the same slice.
set_property IOB FALSE [get_cells -filter {IS_SEQUENTIAL} *Reg0*]
