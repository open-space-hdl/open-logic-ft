###############################################################################
# Copyright (c) 2024 by Oliver Bruendler, Switzerland
# Authors: Oliver Bruendler
###############################################################################

namespace eval olo_import_sources {
    
    ##################################################################
    # Script
    ##################################################################
    
    #Get Open Logic location
    variable fileLoc [file normalize [file dirname [info script]]]
    variable oloRoot [file normalize $fileLoc/../..]
    
    #Compile
    vcom -2008 -autoorder -work osh $oloRoot/3rdParty/en_cl_fix/hdl/*.vhd
    vcom -2008 -autoorder -work osh $oloRoot/src/*/vhdl/*.vhd
}
